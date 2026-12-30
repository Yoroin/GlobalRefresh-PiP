import SwiftUI
import WidgetKit
import AppIntents
import OSLog

private func displayedState(_ value: WidgetSnapshot?, at now: Date, control: Bool = false) -> WidgetSnapshot.Status {
    let state = WidgetSnapshot.status(value, at: now, control: control)
    return state == .unavailable ? .stale : state
}

private extension WidgetSnapshot {
    func missedTimelineReply(to probe: Self?, at now: Date) -> Bool {
        guard let probe, let owner = launch, let start = self.start,
              owner == probe.launch, start == probe.start, needsTimelineProof(at: now) else { return false }
        return proofDate == probe.proofDate && confirmedUptime == probe.confirmedUptime
    }
}

// A request can be dropped while the control is offscreen. Only currentValue is a read receipt.
private struct ControlDelivery: Codable, Equatable {
    enum Target: String, Codable { case running, paused, stopped, stale }
    private(set) var observed: Target?
    private var observedLaunch: UUID?
    private var lastSeenProof: Date?
    private var pendingLaunch: UUID?
    private var revision: String?
    private var pending: Target?
    private var sent: Date?
    private var attempts = 0
    private var lastCappedCheck: Date?
    private var recheckedProof: Date?
    private var recheckSent: Date?
    private var manualLaunch: UUID?
    private var manualProof: Date?

    // A manual check invalidates just the displayed proof, not the shared PiP state.
    mutating func requestManualCheck(launch: UUID?, proof: Date?) {
        manualLaunch = launch
        manualProof = proof
    }

    func needsManualReply(launch: UUID?, proof: Date) -> Bool {
        launch != nil && launch == manualLaunch && proof == manualProof
    }

    // A missed timeline reply warrants a fresh control read, not a state change.
    // Reserve all normal retries for a real close or the 120 s deadline.
    mutating func claimRecheck(_ target: Target, launch: UUID?, proof: Date, at now: Date) -> Bool {
        guard let launch, observedLaunch == launch, observed == target,
              target == .running || target == .paused, pending == nil,
              recheckedProof != proof else { return false }
        recheckedProof = proof
        recheckSent = now
        return true
    }

    private var retryDelay: TimeInterval { attempts == 1 ? 12 : 45 }

    // Correct a previously lit control or a historical timestamp. Anchor retries to actual sends,
    // so delayed or duplicate timeline callbacks never postpone a correction.
    var nextCorrectionCheck: Date? {
        guard observed == .running || observed == .paused || lastSeenProof != nil,
              pending == .stopped || pending == .stale,
              (1...2).contains(attempts) else { return nil }
        return sent?.addingTimeInterval(retryDelay)
    }

    mutating func prepare(revision current: String) {
        guard revision != current else { return }
        // A cached read or exhausted retry budget belongs to the old extension.
        self = ControlDelivery()
        revision = current
    }

    mutating func read(_ target: Target, launch: UUID? = nil, lastSeen: Date? = nil) {
        lastSeenProof = target == .running ? lastSeen : nil
        observed = lastSeenProof == nil ? target : .stale
        observedLaunch = (target == .running || target == .paused) ? launch : nil
        pending = nil
        pendingLaunch = nil
        attempts = 0
        sent = nil
        lastCappedCheck = nil
    }

    mutating func claim(_ target: Target, at now: Date, deferRequest: Bool = false, launch: UUID? = nil,
                        proof: Date? = nil) -> Int? {
        let owner = (target == .running || target == .paused) ? launch : nil
        // Re-reading the same history is neither a live reply nor a delivered expiry.
        if target == .running, let lastSeenProof, proof == lastSeenProof, owner == observedLaunch { return nil }
        if lastSeenProof == nil, observed == target && observedLaunch == owner {
            if pending != nil { read(target, launch: owner) }
            return nil
        }
        if pending != target || pendingLaunch != owner {
            pending = target
            pendingLaunch = owner
            attempts = 0
            sent = nil
            lastCappedCheck = nil
        }
        guard !deferRequest else { return nil }
        if attempts >= 3 {
            // Only a previously lit tile needs long-term correction. A routine
            // timeline read isn't a delivery, so it must not postpone every retry.
            guard observed == .running || observed == .paused,
                  target != .running && target != .paused else { return nil }
            let elapsed = now.timeIntervalSince(sent ?? .distantPast)
            let quiet = now.timeIntervalSince(lastCappedCheck ?? sent ?? now)
            if quiet >= 60 || quiet < -5 { lastCappedCheck = now }
            let interval: TimeInterval = attempts == 3 ? 2_700 : (attempts == 4 ? 7_200 : 14_400)
            guard elapsed < -5 || elapsed >= interval || (elapsed >= 2_700 && quiet >= 2_700) else { return nil }
            lastCappedCheck = now
        } else if let sent {
            let elapsed = now.timeIntervalSince(sent)
            // Coalesce families in this pass, not the next wake or unlock pass.
            guard elapsed < -5 || elapsed >= retryDelay else { return nil }
        }
        attempts += 1
        sent = now
        return attempts
    }
}

private enum ControlFeedback {
    private static let lock = NSLock()
    private static let key = "globalrefresh.control.delivery.v1"
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "GlobalRefresh", category: "WindowControl")

    private static func target(_ state: WidgetSnapshot.Status) -> ControlDelivery.Target {
        switch state {
        case .running: return .running
        case .paused: return .paused
        case .stopped: return .stopped
        case .stale, .unavailable: return .stale
        }
    }

    // Local to this extension; no App Group or additional signing entitlement.
    private static func update<T>(_ change: (inout ControlDelivery) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        let defaults = UserDefaults.standard
        let previous = defaults.data(forKey: key)
        let original = previous.flatMap { try? JSONDecoder().decode(ControlDelivery.self, from: $0) } ?? ControlDelivery()
        var receipt = original
        receipt.prepare(revision: WindowWidgetVersion.current)
        let result = change(&receipt)
        if receipt != original, let data = try? JSONEncoder().encode(receipt) { defaults.set(data, forKey: key) }
        return result
    }

    static func read(_ state: WidgetSnapshot.Status, launch: UUID?, lastSeen: Date?) {
        update { $0.read(target(state), launch: launch, lastSeen: lastSeen) }
    }

    static func requestManualCheck(_ value: WidgetSnapshot?) {
        update { $0.requestManualCheck(launch: value?.launch, proof: value?.proofDate) }
        logger.notice("Control manual refresh requested")
    }

    static func needsManualReply(_ value: WidgetSnapshot) -> Bool {
        update { $0.needsManualReply(launch: value.launch, proof: value.proofDate) }
    }

    @discardableResult
    static func reconcile(_ value: WidgetSnapshot?, at now: Date, source: String, probe: WidgetSnapshot? = nil) -> Date? {
        guard #available(iOSApplicationExtension 18.0, *), ControlSigning.current.allowsControl else { return nil }
        let state = displayedState(value, at: now, control: true)
        let verifying = state.isRunning && value.map(needsManualReply) == true
        let next: ControlDelivery.Target = verifying ? .stale : target(state)
        if let value, value.missedTimelineReply(to: probe, at: now),
           update({ $0.claimRecheck(next, launch: value.launch, proof: value.proofDate, at: now) }) {
            logger.notice("Control recheck: no timeline reply age=\(Int(now.timeIntervalSince(value.proofDate)))s")
            ControlCenter.shared.reloadControls(ofKind: WidgetSnapshot.controlKind)
            return nil
        }
        // A fresh heartbeat cancels old retries, but let the host issue the initial reload.
        let fresh = (next == .running || next == .paused) &&
            value.map { (0..<4).contains(now.timeIntervalSince($0.confirmed)) } == true
        let decision = update { delivery -> (attempt: Int?, nextCheck: Date?) in
            let noReader = delivery.observed == nil && next == .stopped
            let attempt = delivery.claim(next, at: now, deferRequest: fresh || noReader,
                                         launch: value?.launch, proof: value?.proofDate)
            return (attempt, delivery.nextCorrectionCheck)
        }
        guard let attempt = decision.attempt else { return decision.nextCheck }
        logger.notice("Control compensation source=\(source, privacy: .public) target=\(next.rawValue, privacy: .public) attempt=\(attempt)")
        ControlCenter.shared.reloadControls(ofKind: WidgetSnapshot.controlKind)
        return decision.nextCheck
    }
}

struct ShortcutsProvider: TimelineProvider {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "GlobalRefresh", category: "WidgetTimeline")
    let kind: String

    func placeholder(in context: Context) -> ShortcutEntry { ShortcutEntry() }
    static var host: String? {
        let parent = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        let fallback = Bundle.main.bundleIdentifier?.split(separator: ".").dropLast().joined(separator: ".")
        return Bundle(url: parent)?.bundleIdentifier ?? fallback
    }

    static func snapshot() -> WidgetSnapshot? {
        guard let host else { return nil }
        return WidgetSnapshot.read(host: host)
    }

    private func entry(_ value: WidgetSnapshot?, at date: Date) -> ShortcutEntry {
        ShortcutEntry(date: date, confirmed: value?.proofDate, status: displayedState(value, at: date),
                      hz: value?.displayedHz(at: date))
    }

    func getSnapshot(in context: Context, completion: @escaping (ShortcutEntry) -> Void) {
        guard !context.isPreview else { return completion(ShortcutEntry()) }
        let value = Self.snapshot()
        let now = Date()
        ControlFeedback.reconcile(value, at: now, source: "snapshot")
        completion(entry(value, at: now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ShortcutEntry>) -> Void) {
        let value = Self.snapshot()
        guard !context.isPreview, let host = Self.host, value?.needsTimelineProof(at: Date()) == true else {
            return makeTimeline(value, context: context, completion: completion)
        }
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(rawValue: WidgetSnapshot.timelineProbe(host: host) as CFString), nil, nil, true)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.25) {
            makeTimeline(Self.snapshot(), probe: value, context: context, completion: completion)
        }
    }

    private func makeTimeline(_ value: WidgetSnapshot?, probe: WidgetSnapshot? = nil,
                              context: Context, completion: @escaping (Timeline<ShortcutEntry>) -> Void) {
        let now = Date()
        let plan = value?.timeline(at: now)
        var reload = plan?.reload ?? now.addingTimeInterval(900)
        if !context.isPreview, let check = ControlFeedback.reconcile(value, at: now, source: "timeline", probe: probe) {
            reload = min(reload, check)
        }
        let entries = (plan?.dates ?? [now]).map { entry(value, at: $0) }
        let age = value.map { Int(now.timeIntervalSince($0.proofDate)) } ?? -1
        let sampleAge = value.map { Int(now.timeIntervalSince($0.confirmed)) } ?? -1
        let status = entries.first?.status.caption ?? "-"
        Self.log.notice("Widget timeline kind=\(kind, privacy: .public) family=\(context.family.rawValue) status=\(status, privacy: .public) age=\(age)s sample=\(sampleAge)s")
        completion(Timeline(entries: entries, policy: .after(reload)))
    }
}


// Separate from the Home Screen intent, which can start the host to recover its state.
@available(iOSApplicationExtension 18.0, *)
struct RefreshSelfControlStatus: AppIntent {
    static let title: LocalizedStringResource = "刷新悬浮窗状态"
    static let isDiscoverable = false
    static let openAppWhenRun = false
    #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .widgetKitExtension }
    #endif

    func perform() async throws -> some IntentResult {
        guard ControlSigning.current.allowsControl else { return .result() }
        ControlFeedback.requestManualCheck(ShortcutsProvider.snapshot())
        WindowStatusReload.request()
        return .result()
    }
}

@available(iOSApplicationExtension 18.0, *)
private struct SelfRefreshControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WidgetSnapshot.refreshControlKind) {
            ControlWidgetButton(action: RefreshSelfControlStatus()) {
                Label("刷新悬浮窗状态", systemImage: "arrow.triangle.2.circlepath")
            }
        }.displayName("全局高刷 · 刷新状态")
    }
}

// A cached snapshot from before this request cannot acknowledge it.
private struct WindowControlCheck {
    let owner: UUID
    let session: Date
    let previous: TimeInterval?
    let sent: TimeInterval

    func accepts(owner: UUID?, start: Date?, proof: TimeInterval?, now: TimeInterval) -> Bool {
        guard self.owner == owner, session == start, let proof, proof != previous else { return false }
        return proof >= sent && proof <= now && now - sent < 1
    }

    func isHistory(owner: UUID?, start: Date?, proof: TimeInterval?) -> Bool {
        guard self.owner == owner, session == start, let proof else { return false }
        return proof == previous && proof < sent
    }
}

@available(iOSApplicationExtension 18.0, *)
struct SelfWindowControl: ControlWidget {
    // The reply belongs only to this control read. Never persist it in the shared snapshot.
    struct Reading {
        let snapshot: WidgetSnapshot?
        var replied = false
    }

    struct Provider: ControlValueProvider {
        var previewValue: Reading { Reading(snapshot: WidgetSnapshot(start: nil, confirmed: Date())) }
        private func verifiedSnapshot() async throws -> Reading {
            guard var record = ShortcutsProvider.snapshot() else { return Reading(snapshot: nil) }
            guard let start = record.start else { return Reading(snapshot: record) }
            guard let owner = record.launch, let host = ShortcutsProvider.host else {
                record.needsConfirmation = true
                return Reading(snapshot: record)
            }
            let check = WindowControlCheck(owner: owner, session: start, previous: record.confirmedUptime,
                                           sent: ProcessInfo.processInfo.systemUptime)
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(rawValue: WidgetSnapshot.controlProbe(host: host) as CFString), nil, nil, true)
            for delay in [80, 160, 260] {
                try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
                guard let latest = ShortcutsProvider.snapshot() else { return Reading(snapshot: nil) }
                record = latest
                guard record.start != nil else { return Reading(snapshot: record) }
                if check.accepts(owner: record.launch, start: record.start, proof: record.confirmedUptime,
                                 now: ProcessInfo.processInfo.systemUptime) {
                    return Reading(snapshot: record, replied: true)
                }
            }
            if record.launch == owner, record.start == start {
                CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                    CFNotificationName(rawValue: WidgetSnapshot.controlRetry(host: host) as CFString), nil, nil, true)
            }
            if record.suspended == true || ControlFeedback.needsManualReply(record) ||
                !check.isHistory(owner: record.launch, start: record.start, proof: record.confirmedUptime) {
                record.needsConfirmation = true
            }
            return Reading(snapshot: record)
        }

        func currentValue() async throws -> Reading {
            let reading = try await verifiedSnapshot()
            let snapshot = reading.snapshot
            let now = Date()
            let state = displayedState(snapshot, at: now, control: true)
            ControlFeedback.read(state, launch: snapshot?.launch, lastSeen: reading.replied ? nil : snapshot?.proofDate)
            let age = snapshot.map { Int(now.timeIntervalSince($0.proofDate)) } ?? -1
            let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "GlobalRefresh", category: "WindowControl")
            let status = !reading.replied && state.isRunning ? "lastSeen" : state.caption
            log.notice("Control read status=\(status, privacy: .public) age=\(age)s replied=\(reading.replied)")
            return reading
        }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WidgetSnapshot.controlKind, provider: Provider()) { reading in
            let snapshot = reading.snapshot
            let state = displayedState(snapshot, at: Date(), control: true)
            let label = state.controlLabel(proof: snapshot?.proofDate)
            let on = reading.replied && state.isRunning
            let action = SetSelfWindow(displayedLaunch: on ? snapshot?.launch : nil)
            ControlWidgetToggle(label.title, isOn: on, action: action) { _ in
                Label(label.caption, systemImage: label.symbol)
            }.tint(state.controlTint)
        }.displayName("全局高刷 · 悬浮窗").description("以最小高度开启或关闭自签版悬浮窗")
    }
}

struct RefreshActionWidget: Widget {
    let hidden: Bool
    init() { hidden = false }
    init(hidden: Bool) { self.hidden = hidden }
    var families: [WidgetFamily] {
        if #available(iOSApplicationExtension 16.0, *) {
            return [.systemSmall, .accessoryCircular, .accessoryRectangular]
        }
        return [.systemSmall]
    }
    var body: some WidgetConfiguration {
        let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        let title = hidden ? (chinese ? "开启并隐藏" : "Start & Hide") : (chinese ? "开启悬浮窗" : "Start PiP")
        let kind = WidgetSnapshot.kinds[hidden ? 1 : 0]
        return StaticConfiguration(kind: kind, provider: ShortcutsProvider(kind: kind)) { entry in
            ShortcutFace(hidden: hidden, title: title, entry: entry)
        }
        .configurationDisplayName(title)
        .description(chinese ? "请先在更多设置中开启快捷指令功能。" : "Enable Shortcuts in More first.")
        .supportedFamilies(families)
    }
}

@main
struct RefreshShortcuts: WidgetBundle {
    var body: some Widget {
        RefreshActionWidget()
        RefreshActionWidget(hidden: true)
        if #available(iOSApplicationExtension 16.1, *) { LiveMeter() }
        // Constructing a ControlWidget action can trap inside WidgetKit before perform().
        if #available(iOSApplicationExtension 18.0, *), ControlSigning.current.allowsControl {
            SelfWindowControl()
            SelfRefreshControl()
        }
    }
}
