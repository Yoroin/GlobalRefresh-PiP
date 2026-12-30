import Foundation
import Security

// Wall time advances while display-link timestamps can stop during sleep.
struct WidgetRecovery {
    enum Action: String { case unlock, resumed, expired, heartbeat }
    var pendingUnlock = false
    var pendingStartupHandoff = false
    private(set) var closed = false

    mutating func close() {
        closed = true
        pendingUnlock = false
        pendingStartupHandoff = false
    }
    private var lastPublish: Date?
    private var lastFrameCheck: Date?

    // An ordinary sample can arrive before the first render callback after unlock.
    mutating func published(at now: Date, active: Bool) -> Action? {
        let recovery: Action?
        if active && pendingUnlock {
            recovery = .unlock
        } else if active, let lastPublish, now.timeIntervalSince(lastPublish) >= WidgetSnapshot.lifetime {
            recovery = .expired
        } else {
            recovery = nil
        }
        lastPublish = now
        if active { pendingUnlock = false }
        return recovery
    }

    func canRetry(at now: Date) -> Bool {
        guard !closed, !pendingUnlock, let lastPublish else { return false }
        return (0..<WidgetSnapshot.lifetime).contains(now.timeIntervalSince(lastPublish))
    }

    mutating func check(at now: Date, frame: Bool) -> Action? {
        guard !closed else { return nil }
        let age = lastPublish.map { now.timeIntervalSince($0) } ?? .infinity
        let gap = lastFrameCheck.map { now.timeIntervalSince($0) }
        if frame { lastFrameCheck = now }
        if pendingUnlock { return .unlock }
        if age < 0 || age >= WidgetSnapshot.lifetime { return .expired }
        if frame, let gap, gap >= 15, age >= 5 { return .resumed }
        return age >= 45 ? .heartbeat : nil
    }
}

struct WidgetSnapshot: Codable {
    static let kinds = ["SelfStart", "SelfStartHidden"]
    static let controlKind = "SelfWindowControl"
    static let refreshControlKind = "SelfCheckWindow"
    let start: Date?
    let confirmed: Date
    var suspended: Bool? = nil
    var hz: Int?
    var needsConfirmation: Bool? = nil
    var windowConfirmedAt: Date?
    var proofDate: Date { windowConfirmedAt ?? confirmed }
    var confirmedUptime: TimeInterval?

    func displayedHz(at date: Date) -> Int? {
        guard case .running = Self.status(self, at: date), date < sampleDeadline,
              let hz, hz > 0 else { return nil }
        return hz
    }
    // A receipt from an earlier launch or a previous signature is not proof of sharing.
    static let launchID = UUID()
    var launch: UUID? = Self.launchID
    static let lifetime: TimeInterval = 60
    static let windowLifetime: TimeInterval = 120
    var sampleDeadline: Date { confirmed.addingTimeInterval(Self.lifetime) }
    var widgetDeadline: Date { expires }
    var expires: Date { proofDate.addingTimeInterval(Self.windowLifetime) }
    var previousSession: Bool { start != nil && launch != Self.launchID }

    func pending(for session: Date) -> Self? {
        guard start == session, launch == Self.launchID, needsConfirmation != true else { return nil }
        var copy = self
        copy.needsConfirmation = true
        return copy
    }

    // SwiftUI's timer omits leading fields. WidgetKit handles the ticking digits.
    static func timerPrefix(elapsed: TimeInterval) -> String {
        switch elapsed {
        case ..<600: return "00:0"
        case ..<3600: return "00:"
        case ..<36000: return "0"
        default: return ""
        }
    }

    func timerBoundaries(after now: Date) -> [Date] {
        guard let start else { return [] }
        return [600, 3600, 36000].map { start.addingTimeInterval($0) }
            .filter { now < $0 && $0 < widgetDeadline }
    }

    static func probeName(host: String) -> String { host + ".checkSelfWidget" }
    static func timelineProbe(host: String) -> String { host + ".windowTimelineProbe" }
    static func controlProbe(host: String) -> String { host + ".windowControlProbe" }
    static func controlRetry(host: String) -> String { host + ".windowControlRetry" }

    func needsTimelineProof(at now: Date) -> Bool {
        guard now.timeIntervalSince(proofDate) >= 15 else { return false }
        switch Self.status(self, at: now) {
        case .running, .paused: return true
        default: return false
        }
    }

    enum Status: Equatable { case running(Date), paused, stopped, stale, unavailable }

    static func status(_ value: Self?, at date: Date, control: Bool = false) -> Status {
        guard let value else { return .unavailable }
        guard let start = value.start else { return .stopped }
        if value.needsConfirmation == true { return .stale }
        if let uptime = value.confirmedUptime {
            let elapsed = ProcessInfo.processInfo.systemUptime - uptime
            guard (0..<windowLifetime).contains(elapsed) else { return .stale }
        }
        // Avoid weak Foundation Date comparison imports on older iOS runtimes.
        guard value.confirmed.timeIntervalSince(start) >= 0, date.timeIntervalSince(value.proofDate) >= -5 else { return .stale }
        guard date < (control ? value.expires : value.widgetDeadline) else { return .stale }
        return value.suspended == true ? .paused : .running(start)
    }

    // A missing heartbeat during sleep isn't proof the window has stopped.
    func timeline(at now: Date) -> (dates: [Date], reload: Date) {
        var dates: Set<Date> = [now]
        var reload = now.addingTimeInterval(900)
        switch Self.status(self, at: now) {
        case .running, .paused:
            if suspended != true { dates.formUnion(timerBoundaries(after: now)) }
            if displayedHz(at: now) != nil { dates.insert(sampleDeadline) }
            dates.insert(widgetDeadline)
            reload = widgetDeadline.addingTimeInterval(1)
            for offset in [50.0, 95.0] {
                let check = proofDate.addingTimeInterval(offset)
                if check.timeIntervalSince(now) >= 5 { reload = check; break }
            }
        case .stale:
            let age = now.timeIntervalSince(proofDate)
            if start != nil, age >= -5 {
                if age < 180 {
                    reload = max(now.addingTimeInterval(15), proofDate.addingTimeInterval(180))
                } else if age < 480 {
                    reload = max(now.addingTimeInterval(45), proofDate.addingTimeInterval(480))
                }
            }
        case .stopped, .unavailable:
            break
        }
        return (dates.sorted(), reload)
    }

    // Use the host's default signing group; the extension can read only authorized groups.
    private static func query(_ host: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "globalrefresh.self.pip.v1",
         kSecAttrAccount as String: host]
    }

    static func receiptNotice(host: String) -> String { host + ".widgetReceiptReady" }

    private static func data(_ query: [String: Any], group: String) -> Data? {
        var q = query
        q[kSecAttrAccessGroup as String] = group
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func latestRecord(host: String) -> (value: Self, group: String)? {
        // A re-sign can leave the same service in more than one authorized group.
        // Enumerate attributes only; password data must be requested one item at a time.
        let base = query(host)
        var q = base
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return nil }
        return items.compactMap { item -> (value: Self, group: String)? in
            guard let group = item[kSecAttrAccessGroup as String] as? String,
                  let bytes = data(base, group: group),
                  let value = try? JSONDecoder().decode(Self.self, from: bytes) else { return nil }
            return (value, group)
        }.max { $0.value.confirmed < $1.value.confirmed }
    }

    static func read(host: String) -> Self? {
        guard let record = latestRecord(host: host) else { return nil }
        #if SELF_WIDGET
        if let launch = record.value.launch {
            acknowledge(launch, host: host, group: record.group)
        }
        #endif
        return record.value
    }

    private static func receipt(_ host: String) -> [String: Any] {
        var q = query(host)
        q[kSecAttrService as String] = "globalrefresh.self.widget.receipt.v1"
        return q
    }

    #if SELF_WIDGET
    private static let receiptLock = NSLock()
    private static var acknowledged: (launch: UUID, group: String)?

    private static func acknowledge(_ launch: UUID, host: String, group: String) {
        receiptLock.lock()
        defer { receiptLock.unlock() }
        guard acknowledged?.launch != launch || acknowledged?.group != group else { return }
        // Reply in the actual group read, even if the extension defaults to a different one.
        var q = receipt(host)
        q[kSecAttrAccessGroup as String] = group
        if save(Data(launch.uuidString.utf8), query: q) == errSecSuccess {
            acknowledged = (launch, group)
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(rawValue: receiptNotice(host: host) as CFString), nil, nil, true)
        }
    }
    #else
    static func verifiedSnapshot(host: String) -> Self? {
        guard let record = latestRecord(host: host), record.value.launch == launchID,
              data(receipt(host), group: record.group) == Data(launchID.uuidString.utf8) else { return nil }
        return record.value
    }
    #endif

    func write(host: String) -> OSStatus {
        guard let data = try? JSONEncoder().encode(self) else { return errSecParam }
        return Self.save(data, query: Self.query(host))
    }

    private static func save(_ data: Data, query q: [String: Any]) -> OSStatus {
        let fields: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let added = SecItemAdd(q.merging(fields) { _, value in value } as CFDictionary, nil)
        guard added == errSecDuplicateItem else { return added }
        return SecItemUpdate(q as CFDictionary, fields as CFDictionary)
    }
}

extension WidgetSnapshot.Status {
    func controlLabel(proof: Date?, language: String = Locale.preferredLanguages.first ?? "en")
        -> (title: String, caption: String, symbol: String) {
        func text(_ simplified: String, _ traditional: String, _ english: String) -> String {
            if language.hasPrefix("zh-Hant") { return traditional }
            return language.hasPrefix("zh") ? simplified : english
        }
        if case .running = self, let proof {
            let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute, .second], from: proof)
            let time = String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
            return (text("上次在线", "上次在線", "Last seen"), time, "pip")
        }
        let title = text("悬浮窗", "浮動視窗", "Overlay")
        switch self {
        case .paused: return (title, text("已暂停", "已暫停", "Paused"), "pip")
        case .stopped: return (title, text("已关闭", "已關閉", "Off"), "pip")
        case .running, .stale, .unavailable:
            return (title, text("待确认", "待確認", "Unconfirmed"), "clock.arrow.circlepath")
        }
    }
}

#if os(iOS)
import AppIntents
import WidgetKit
import SwiftUI

enum WindowStatusReload {
    static func request(includeControl: Bool = true, includeTimelines: Bool = true) {
        // During termination the app may lose its XPC connections before the last request.
        if includeControl, #available(iOS 18.0, *), ControlSigning.current.allowsControl {
            ControlCenter.shared.reloadControls(ofKind: WidgetSnapshot.controlKind)
        }
        guard includeTimelines else { return }
        // Both action kinds share a single status, including their Lock Screen families.
        for kind in WidgetSnapshot.kinds {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }
}

enum WindowWidgetVersion {
    static let current: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "6:" + version + ":" + build
    }()
}

extension WidgetSnapshot.Status {
    var controlTint: Color { self == .paused ? .orange : .blue }

    var isRunning: Bool {
        if case .running = self { return true }
        if case .paused = self { return true }
        return false
    }
    var caption: String {
        let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        switch self {
        case .running: return chinese ? "运行中" : "Running"
        case .paused: return chinese ? "已暂停" : "Paused"
        case .stopped: return chinese ? "已关闭" : "Off"
        case .stale: return chinese ? "待确认" : "Check status"
        case .unavailable: return chinese ? "状态未共享" : "Not shared"
        }
    }
    var tint: Color {
        switch self {
        case .running: return .green
        case .stopped, .unavailable: return .gray
        case .paused, .stale: return .orange
        }
    }
}

#if SELF_ISLAND || SELF_WIDGET
struct ShortcutEntry: TimelineEntry {
    var date = Date()
    var confirmed: Date?
    var status: WidgetSnapshot.Status = .stopped
    var hz: Int?
}

struct ShortcutFace: View {
    @Environment(\.widgetFamily) private var systemFamily
    let hidden: Bool
    let title: String
    let entry: ShortcutEntry
    var previewFamily: WidgetFamily?
    private var family: WidgetFamily { previewFamily ?? systemFamily }
    private var status: WidgetSnapshot.Status { entry.status }
    private var symbol: String { hidden ? "eye.slash.fill" : "pip.enter" }
    private var chinese: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") == true }

    @ViewBuilder private var elapsed: some View {
        if case let .running(start) = status {
            let prefix = WidgetSnapshot.timerPrefix(elapsed: entry.date.timeIntervalSince(start))
            Text("\(prefix)\(Text(start, style: .timer))")
        } else {
            Text(verbatim: status == .stopped ? "00:00:00" : "--:--:--")
        }
    }

    private var timestamp: some View {
        HStack(spacing: 3) {
            Text(chinese ? "刷新" : "Updated")
            if let date = entry.confirmed {
                Text(date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                    .monospacedDigit()
            } else { Text(verbatim: "--:--:--") }
        }.font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.72)
    }

    private var rate: some View {
        Group {
            if case .running = status, let hz = entry.hz {
                Text(verbatim: "\(hz) Hz").monospacedDigit()
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var desktop: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(status.tint).frame(width: 7, height: 7)
                Text(status.caption).font(.subheadline.bold()).foregroundStyle(status.tint)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                if #available(iOS 17.0, *) {
                    Button(intent: RefreshSelfStatus()) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .semibold))
                            .frame(width: 32, height: 32).background(.quaternary, in: Circle())
                    }.buttonStyle(.plain).accessibilityLabel(chinese ? "刷新状态" : "Refresh status")
                }
            }
            Spacer(minLength: 0)
            elapsed.font(.system(size: 28, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.58)
            timestamp
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                if #available(iOS 16.0, *) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            Image(systemName: symbol)
                            Text(title)
                        }
                        Text(title)
                    }
                } else {
                    Label(title, systemImage: symbol)
                }
                Spacer(minLength: 0)
                rate.fixedSize()
            }
            .font(.system(size: 12, weight: .bold)).lineLimit(1).minimumScaleFactor(0.72)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder private var face: some View {
        if status == .unavailable {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title2)
                Text(title).font(.caption.bold()).lineLimit(2).minimumScaleFactor(0.65)
                    .multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if family == .systemSmall {
            desktop
        } else if #available(iOS 16.0, *), family == .accessoryCircular {
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    Text(status.caption).font(.caption2.bold())
                    elapsed.font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                        .multilineTextAlignment(.center)
                }.lineLimit(1).minimumScaleFactor(0.55).padding(.horizontal, 4)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Label(status.caption, systemImage: symbol).font(.caption.bold())
                    rate
                }
                elapsed.font(.headline).monospacedDigit()
                timestamp
            }.lineLimit(1).minimumScaleFactor(0.65)
        }
    }

    var body: some View {
        let background = Color(uiColor: .systemBackground)
        if previewFamily != nil {
            face.allowsHitTesting(false)
        } else {
            widgetContent(background)
        }
    }

    private func widgetContent(_ background: Color) -> some View {
        Group {
            if #available(iOS 17.0, *) {
                face.containerBackground(for: .widget) { background }
            } else if family == .systemSmall {
                face.padding().background(background)
            } else {
                face
            }
        }
        .widgetURL(URL(string: hidden ? "globalrefresh://startandhide" : "globalrefresh://start"))
    }
}

@available(iOS 17.0, *)
struct RefreshSelfStatus: AppIntent {
    static let title: LocalizedStringResource = "刷新悬浮窗状态"
    static let isDiscoverable = false
    static let openAppWhenRun = false
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    func perform() async throws -> some IntentResult {
        #if SELF_WIDGET
        // Only probe on a manual refresh. A missed reply is not proof of termination.
        if let value = ShortcutsProvider.snapshot(), value.start != nil,
           let host = ShortcutsProvider.host {
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(rawValue: WidgetSnapshot.probeName(host: host) as CFString), nil, nil, true)
            for _ in 0..<8 {
                try await Task.sleep(nanoseconds: 100_000_000)
                if ShortcutsProvider.snapshot()?.confirmed != value.confirmed { break }
            }
        }
        WindowStatusReload.request()
        #else
        await PiPWidgetPublisher.refreshOnDemand()
        #endif
        return .result()
    }
}

@available(iOS 18.0, *)
struct SetSelfWindow: SetValueIntent {
    static let title: LocalizedStringResource = "控制悬浮窗"
    static let isDiscoverable = false
    static let openAppWhenRun = true
    #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    #endif
    @Parameter(title: "开启") var value: Bool
    @Parameter(title: "显示会话") var displayedLaunch: String?

    init() {}
    init(displayedLaunch: UUID?) {
        self.displayedLaunch = displayedLaunch?.uuidString
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !SELF_WIDGET
        // The system may keep an older tile after re-signing.
        guard ControlSigning.current.allowsControl else { return .result() }
        guard let target = await PiPWidgetPublisher.controlTarget(value, displayedLaunch: displayedLaunch) else {
            AppDebugLogger.logRuntime("Control decision: ignored outdated request target=\(value)")
            ControlCenter.shared.reloadControls(ofKind: WidgetSnapshot.controlKind)
            return .result()
        }
        AppDebugLogger.logRuntime("Control decision: target=\(value) resolved=\(target) linked=\(displayedLaunch != nil)")
        await SelfControlRequest.submit(target)
        #endif
        return .result()
    }
}
#endif
#endif
