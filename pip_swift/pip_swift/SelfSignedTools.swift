import SwiftUI
import MessageUI
import WidgetKit

@MainActor
enum SelfControlRequest {
    private struct Request {
        let id = UUID()
        let value: Bool
        let reply: CheckedContinuation<Void, Never>
        var applied = false
    }
    private static var request: Request?
    static var pending: Bool? {
        guard let request, !request.applied else { return nil }
        return request.value
    }

    // WidgetKit reads the value when the intent returns, not when AVKit accepts a request.
    static func submit(_ value: Bool) async {
        guard !Task.isCancelled else { return }
        await withCheckedContinuation { reply in
            if let previous = request { finish(previous.id, reason: "superseded") }
            let next = Request(value: value, reply: reply)
            request = next
            let id = next.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { finish(id, reason: "timeout") }
            NotificationCenter.default.post(name: PiPShortcutActionCenter.didRequestActionNotification, object: nil)
        }
    }

    static func markApplied() { request?.applied = true }

    static func published(active: Bool) {
        guard let request, request.applied, request.value == active else { return }
        finish(request.id, reason: "published")
    }

    private static func finish(_ id: UUID, reason: String) {
        guard let completed = request, completed.id == id else { return }
        request = nil
        AppDebugLogger.logRuntime("Control settled: \(reason), target=\(completed.value), applied=\(completed.applied)")
        completed.reply.resume()
    }
}

extension Notification.Name {
    static let selfWidgetProbe = Notification.Name("SelfWidgetProbe")
    static let selfTimelineProbe = Notification.Name("SelfTimelineProbe")
    static let selfControlProbe = Notification.Name("SelfControlProbe")
}

// Lock isn't a stop signal. This timer is not a background assertion: it can run
// only while iOS still schedules the app. The owner checks the actual AVKit controller.
final class LockedWindowPulse {
    private var timer: Timer?
    private var nextUnlockProbe: Date?

    func start(at now: Date = Date(), _ verify: @escaping () -> Void) {
        stop()
        // WillBecomeUnavailable can precede the actual lock. Only a missed
        // unlock uses this grace period; the system notification is immediate.
        nextUnlockProbe = now.addingTimeInterval(3)
        let interval: TimeInterval = 45
        let timer = Timer(fire: Date().addingTimeInterval(interval), interval: interval, repeats: true) {
            [weak self] tick in
            guard self?.timer === tick else { tick.invalidate(); return }
            verify()
        }
        timer.tolerance = 2
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func shouldProbeUnlock(at now: Date = Date()) -> Bool {
        guard let nextUnlockProbe, now.timeIntervalSince(nextUnlockProbe) >= 0 else { return false }
        self.nextUnlockProbe = now.addingTimeInterval(1)
        return true
    }

    func stop() {
        nextUnlockProbe = nil
        timer?.invalidate()
        timer = nil
    }

    deinit { stop() }
}

// Queue-confined. A write request is not evidence that the control was refreshed.
struct WindowControlRecovery {
    private var session: Date?
    private var lastProof: Date?
    private var retry = false
    private var retryAvailable = false

    // One late correction per independent PiP publication. A probe reply cannot rearm it.
    mutating func claimLateReply(for start: Date) -> Bool {
        guard retryAvailable, session == start, lastProof != nil else { return false }
        retryAvailable = false
        return true
    }

    mutating func record(saved: Bool, start: Date?, verified: Bool, at date: Date, lifetime: TimeInterval) -> Bool {
        guard saved else { retry = true; return false }
        let proof = start != nil && verified ? date : nil
        retryAvailable = proof != nil
        defer {
            session = start
            lastProof = proof
            retry = false
        }
        if retry || session != start { return true }
        guard let previous = lastProof, let proof else { return (lastProof == nil) != (proof == nil) }
        let gap = proof.timeIntervalSince(previous)
        return gap < 0 || gap >= lifetime
    }
}

// Only the publisher queue can attest a previous interrupted window.
struct WindowControlHandoff {
    private let defaults: UserDefaults
    private let launch: UUID
    private let key = "window.control.openOwner.v1"
    private var openedHere = false
    private var active = false
    private var consumed: UUID?
    private var interrupted: UUID?

    init(launch: UUID, defaults: UserDefaults = .standard) {
        self.launch = launch
        self.defaults = defaults
    }

    mutating func record(open: Bool) {
        guard active != open else { return }
        active = open
        if open {
            openedHere = true
            defaults.set(launch.uuidString, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    mutating func rememberInterrupted(_ owner: UUID?) {
        guard !openedHere, let owner, owner != launch,
              defaults.string(forKey: key) == owner.uuidString else { return }
        interrupted = owner
    }

    mutating func resolve(_ value: Bool, displayedLaunch: String?) -> Bool? {
        guard !value else { return true }
        let prior: UUID
        if let displayedLaunch {
            guard let id = UUID(uuidString: displayedLaunch), id != launch else { return false }
            prior = id
        } else {
            // A cached toggle can deliver just false, without its optional parameter.
            guard !openedHere, let interrupted else { return false }
            prior = interrupted
        }
        guard consumed != prior else { return nil }
        // An independently opened window has precedence over an old tile.
        if openedHere { return active ? false : nil }
        guard defaults.string(forKey: key) == prior.uuidString else { return nil }
        consumed = prior
        defaults.removeObject(forKey: key)
        return true
    }
}

// Records a reload request, not a delivery receipt. Failed writes must leave it pending.
struct WidgetInstallRefresh {
    private let revision: String
    private let defaults: UserDefaults
    private let key = "window.widget.requestedRevision"
    private var checked = false

    init(revision: String, defaults: UserDefaults = .standard) {
        self.revision = revision
        self.defaults = defaults
    }

    mutating func requestIfNeeded(saved: Bool, request: () -> Void) -> Bool {
        guard saved, !checked else { return false }
        checked = true
        guard defaults.string(forKey: key) != revision else { return false }
        request()
        defaults.set(revision, forKey: key)
        return true
    }
}

// Publisher queue only. Persist cold recovery immediately, but let the first real
// PiP frame replace its idle reload before WidgetKit can throttle the transition.
struct WindowTimelineGate {
    enum Action { case deferOnce, coalesce, reload }
    private var cold = true
    private var pending = false

    mutating func plan(idle: Bool) -> Action {
        guard cold && idle else {
            _ = flush()
            return .reload
        }
        guard !pending else { return .coalesce }
        pending = true
        return .deferOnce
    }

    mutating func flush() -> Bool {
        cold = false
        defer { pending = false }
        return pending
    }
}

enum PiPWidgetPublisher {
    private static var timelineGate = WindowTimelineGate()
    private static var controlRecovery = WindowControlRecovery()
    private static var handoff = WindowControlHandoff(launch: WidgetSnapshot.launchID)
    private static var installRefresh = WidgetInstallRefresh(revision: WindowWidgetVersion.current)

    static func controlTarget(_ value: Bool, displayedLaunch: String?) async -> Bool? {
        await withCheckedContinuation { reply in
            queue.async {
                if !value, displayedLaunch == nil, launchCheckPending, enabled,
                   let host = Bundle.main.bundleIdentifier, let previous = WidgetSnapshot.read(host: host),
                   previous.previousSession {
                    handoff.rememberInterrupted(previous.launch)
                }
                reply.resume(returning: handoff.resolve(value, displayedLaunch: displayedLaunch))
            }
        }
    }

    private static let registerProbe: Void = {
        guard let host = Bundle.main.bundleIdentifier else { return }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .selfWidgetProbe, object: nil)
            }
        }, WidgetSnapshot.probeName(host: host) as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .selfTimelineProbe, object: nil)
            }
        }, WidgetSnapshot.timelineProbe(host: host) as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .selfControlProbe, object: nil)
            }
        }, WidgetSnapshot.controlProbe(host: host) as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                NotificationCenter.default.post(name: .selfControlProbe, object: nil,
                                                userInfo: ["late": true])
            }
        }, WidgetSnapshot.controlRetry(host: host) as CFString, nil, .deliverImmediately)
    }()

    static func listen() {
        if enabled { _ = registerProbe }
    }

    static let enabled = SelfSignedPolicy.widgetInstalled
    private static let queue = DispatchQueue(label: "globalrefresh.widget.state")
    private static var lastError: OSStatus = 0
    private static var controlGeneration: UInt = 0
    // Queue-confined. A cold intent can run before the first successful Keychain read.
    private static var launchCheckPending = true

    static func recoverPreviousWindow() {
        guard enabled, let host = Bundle.main.bundleIdentifier else { return }
        queue.async(qos: .userInitiated) {
            guard launchCheckPending, let previous = WidgetSnapshot.read(host: host) else { return }
            guard previous.previousSession else {
                launchCheckPending = false
                return
            }
            handoff.rememberInterrupted(previous.launch)
            AppDebugLogger.logRuntime("Widget recovery: previous process ended")
            save(WidgetSnapshot(start: nil, confirmed: Date()), host: host, transition: true, coldRecovery: true)
        }
    }

    @MainActor
    static func refreshOnDemand() async {
        guard enabled else { return }
        recoverPreviousWindow()
        let generation = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: controlGeneration) }
        }
        NotificationCenter.default.post(name: .selfWidgetProbe, object: nil)
        // A cold background intent may have no scene yet. Reload the existing
        // evidence once if the observer did not supply a fresh control value.
        await withCheckedContinuation { continuation in
            queue.async {
                if generation == controlGeneration { WindowStatusReload.request() }
                continuation.resume()
            }
        }
    }

    // Refresh only the PiP proof, never a stale Hz sample or the reload schedule.
    static func confirmForTimeline(_ start: Date, paused: Bool, forControl: Bool = false, late: Bool = false) {
        guard enabled, let host = Bundle.main.bundleIdentifier else { return }
        let now = Date(), uptime = ProcessInfo.processInfo.systemUptime
        queue.async {
            guard var state = WidgetSnapshot.read(host: host), state.launch == WidgetSnapshot.launchID,
                  state.start == start, (state.suspended == true) == paused,
                  forControl || state.needsTimelineProof(at: now) else { return }
            if forControl { state.needsConfirmation = nil }
            state.windowConfirmedAt = now
            state.confirmedUptime = uptime
            let result = state.write(host: host)
            if late, forControl, result == 0, controlRecovery.claimLateReply(for: start),
               #available(iOS 18.0, *) {
                WindowStatusReload.request(includeTimelines: false)
            }
            if !forControl || result != 0 { AppDebugLogger.logRuntime("Widget proof control=\(forControl) write=\(result)") }
        }
    }

    static func finishOnExit() {
        guard enabled, let host = Bundle.main.bundleIdentifier else { return }
        let closed = WidgetSnapshot(start: nil, confirmed: Date())
        // Flush prior heartbeats and request every surface before logging or reading back.
        let status = queue.sync { () -> OSStatus in
            _ = timelineGate.flush()
            lastError = closed.write(host: host)
            handoff.record(open: false)
            if lastError == 0 { launchCheckPending = false }
            return lastError
        }
        WindowStatusReload.request()
        AppDebugLogger.logRuntime("Widget closed: write=\(status), reload=all+control")
    }

    static func reloadStatus() {
        guard enabled else { return }
        queue.async {
            guard lastError == 0 else { return }
            WindowStatusReload.request()
        }
    }

    static func checkSharing() async -> (WidgetSnapshot?, OSStatus) {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let host = Bundle.main.bundleIdentifier else {
                    continuation.resume(returning: (nil, errSecParam))
                    return
                }
                let value = WidgetSnapshot.read(host: host)
                let verified = value?.launch == WidgetSnapshot.launchID && WidgetSnapshot.hasReceipt(host: host)
                continuation.resume(returning: (verified ? value : nil, lastError))
            }
        }
    }

    static func publish(_ start: Date?, suspended: Bool = false, transition: Bool = true, at now: Date = Date(),
                        heartbeat: Bool = false, coldRecovery: Bool = false, locked: Bool = false) {
        guard enabled, let host = Bundle.main.bundleIdentifier else { return }
        var hz: Int?
        #if SELF_ISLAND
        if #available(iOS 16.1, *), !locked, start != nil, !suspended { hz = SelfIsland.shared.currentHz }
        #endif
        let snapshot = WidgetSnapshot(start: start, confirmed: now, suspended: suspended, hz: hz,
                                      confirmedUptime: start == nil ? nil : ProcessInfo.processInfo.systemUptime)
        queue.async(qos: transition ? .userInitiated : .utility) {
            save(snapshot, host: host, transition: transition, heartbeat: heartbeat, coldRecovery: coldRecovery)
        }
    }

    private static func save(_ snapshot: WidgetSnapshot, host: String, transition: Bool, heartbeat: Bool = false,
                             coldRecovery: Bool = false) {
        let status = snapshot.write(host: host)
        if snapshot.start == nil || (status == 0 && snapshot.launch == WidgetSnapshot.launchID) {
            handoff.record(open: snapshot.start != nil)
        }
        let state = WidgetSnapshot.status(snapshot, at: Date(), control: true)
        let repair = controlRecovery.record(saved: status == 0, start: snapshot.start,
            verified: state.isRunning,
            at: snapshot.confirmed, lifetime: WidgetSnapshot.windowLifetime)
        let changed = transition || repair || status != lastError
        lastError = status
        if changed {
            let readback = status == 0 && WidgetSnapshot.read(host: host)?.confirmed == snapshot.confirmed
            AppDebugLogger.logRuntime("Widget state: active=\(snapshot.start != nil), write=\(status), readback=\(readback), suspended=\(snapshot.suspended == true)")
        }
        guard status == 0 else { return }
        launchCheckPending = false
        if transition && !coldRecovery {
            let active = snapshot.start != nil
            DispatchQueue.main.async { SelfControlRequest.published(active: active) }
        }
        let action = timelineGate.plan(idle: coldRecovery && snapshot.start == nil)
        if action == .deferOnce {
            AppDebugLogger.logRuntime("Widget cold idle saved; pending timeline")
            queue.asyncAfter(deadline: .now() + 30) { flushIdle() }
        }
        let upgrading = action == .reload && reloadUpgrade()
        // Relay only a confirmed PiP heartbeat, never a rate availability change.
        let relay = heartbeat && state.isRunning
        #if targetEnvironment(simulator)
        if relay && !upgrading { AppDebugLogger.logRuntime("Widget control heartbeat requested") }
        #endif
        if changed || relay || upgrading { controlGeneration &+= 1 }
        if !upgrading {
            WindowStatusReload.request(includeControl: changed || relay, includeTimelines: action == .reload)
        }
    }

    static func finishStartup() {
        guard enabled else { return }
        queue.async { flushIdle() }
    }

    private static func flushIdle() {
        guard timelineGate.flush() else { return }
        if !reloadUpgrade() { WindowStatusReload.request(includeControl: false) }
        AppDebugLogger.logRuntime("Widget cold idle timeline requested")
    }

    private static func reloadUpgrade() -> Bool {
        installRefresh.requestIfNeeded(saved: true) {
            if #available(iOS 18.0, *), ControlSigning.current.allowsControl {
                ControlCenter.shared.reloadAllControls()
            }
            WidgetCenter.shared.reloadAllTimelines()
            AppDebugLogger.logRuntime("Widget upgrade reload requested revision=\(WindowWidgetVersion.current)")
        }
    }
}

enum SelfSignedPolicy {
    static var widgetInstalled: Bool {
        #if SELF_ISLAND
        guard let url = Bundle.main.builtInPlugInsURL else { return false }
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("RefreshWidget.appex").path)
        #else
        return false
        #endif
    }
}

private struct FeedbackDraft: Identifiable {
    let id = UUID()
    static let address = "globalrefresh@163.com"
    let attachment: URL?
    var subject: String { attachment == nil ? "GlobalRefresh " + L10n.text("问题反馈", "Feedback") : "GlobalRefresh " + L10n.text("诊断日志", "Diagnostics") }
    var body: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        return L10n.text("问题描述：\n\n复现步骤：\n\n", "Issue:\n\nSteps:\n\n") + "GlobalRefresh \(version) · \(UIDevice.current.model) · iOS \(UIDevice.current.systemVersion)"
    }
}

private struct FeedbackComposer: UIViewControllerRepresentable {
    let draft: FeedbackDraft
    let close: () -> Void
    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let close: () -> Void
        init(_ close: @escaping () -> Void) { self.close = close }
        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) { close() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(close) }
    func makeUIViewController(context: Context) -> UIViewController {
        let data = draft.attachment.flatMap { try? Data(contentsOf: $0) }
        if MFMailComposeViewController.canSendMail(), draft.attachment == nil || data != nil {
            let composer = MFMailComposeViewController()
            composer.mailComposeDelegate = context.coordinator
            composer.setToRecipients([FeedbackDraft.address])
            composer.setSubject(draft.subject)
            composer.setMessageBody(draft.body, isHTML: false)
            if let data { composer.addAttachmentData(data, mimeType: "text/plain", fileName: "GlobalRefresh-diagnostics.txt") }
            return composer
        }
        var items: [Any] = [FeedbackDraft.address + "\n" + draft.subject + "\n" + draft.body]
        if let url = draft.attachment { items.append(url) }
        let share = UIActivityViewController(activityItems: items, applicationActivities: nil)
        share.completionWithItemsHandler = { _, _, _, _ in close() }
        return share
    }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

enum SelfTool {
    case history
    #if SELF_ISLAND
    case widgets, island
    #endif

    var title: String {
        switch self {
        case .history: return L10n.text("历史运行记录", "Run History")
        #if SELF_ISLAND
        case .widgets: return L10n.text("小组件检查", "Widget Check")
        case .island: return L10n.text("灵动岛", "Dynamic Island")
        #endif
        }
    }
}

extension UIViewController {
    func embedGlassSheet<Content: View>(_ host: UIHostingController<Content>, in contentView: UIView) {
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: contentView.safeAreaLayoutGuide.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: contentView.safeAreaLayoutGuide.bottomAnchor)
        ])
        host.didMove(toParent: self)
    }
}

final class SelfToolSheetController: UIViewController {
    private let tool: SelfTool

    init(_ tool: SelfTool) {
        self.tool = tool
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let contentView = applyLegacyGlassSheetBackground()
        let page = SelfToolPage(tool: tool) { [weak self] in self?.dismiss(animated: true) }
        embedGlassSheet(UIHostingController(rootView: page), in: contentView)
    }
}

private struct ToolSurface: View {
    @Environment(\.displayScale) private var displayScale
    var radius: CGFloat = 14

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        shape.fill(.thinMaterial)
            .overlay(shape.strokeBorder(Color(UIColor.label).opacity(0.75), lineWidth: 1 / max(1, displayScale)))
            .allowsHitTesting(false)
    }
}

private struct SelfToolPage: View {
    let tool: SelfTool
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(tool.title)
                    .font(.system(size: 24, weight: .black))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button(action: done) {
                    Text(L10n.text("完成", "Done"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color(UIColor.systemBlue))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 42)
                        .background(ToolSurface(radius: 12))
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)

            ScrollView {
                Group {
                    switch tool {
                    case .history: SelfSignedTools()
                    #if SELF_ISLAND
                    case .widgets: SelfWidgetCheck()
                    case .island:
                        if #available(iOS 16.1, *) { SelfIslandSettings() }
                    #endif
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
            }
        }
    }
}

private struct SelfSignedTools: View {
    @State private var records = SessionArchive.shared.entries
    @State private var confirmingClear = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("最近 100 次运行 · 仅保存在本机", "Last 100 sessions · On device"))
                .font(.subheadline).foregroundColor(.secondary)
            if records.isEmpty { Text(L10n.text("暂无已结束的运行记录", "No completed sessions")).foregroundColor(.secondary) }
            ForEach(records) { item in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(item.route).font(.headline)
                        Spacer()
                        if !item.hasElapsedTime {
                            Text(L10n.text("已中断", "Interrupted")).font(.caption).foregroundColor(.orange)
                        } else if item.duration == 0 {
                            Text(L10n.text("不足 1 秒", "Under 1 second"))
                        } else {
                            Text(String(format: "%02d:%02d:%02d", item.duration / 3600, item.duration / 60 % 60, item.duration % 60)).monospacedDigit()
                        }
                    }
                    if !item.hasElapsedTime {
                        Text(item.start.formatted(date: .numeric, time: .standard)).font(.caption).foregroundColor(.secondary)
                    } else {
                        Text(item.start.formatted(date: .numeric, time: .standard) + " → " + item.end.formatted(date: Calendar.current.isDate(item.start, inSameDayAs: item.end) ? .omitted : .numeric, time: .standard))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    if item.interrupted && item.hasElapsedTime {
                        Text(item.estimated ? L10n.text("已中断 · 截至最后保存", "Interrupted · through last save") : L10n.text("意外停止", "Unexpected stop")).font(.caption).foregroundColor(.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(ToolSurface())
            }
            if !records.isEmpty {
                Button(L10n.text("清空历史", "Clear History"), role: .destructive) { confirmingClear = true }
                    .frame(minHeight: 44)
                    .confirmationDialog(L10n.text("清空历史？", "Clear history?"), isPresented: $confirmingClear) {
                        Button(L10n.text("确认清空", "Clear"), role: .destructive) {
                            SessionArchive.shared.clear()
                            records = []
                        }
                    }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: SessionArchive.changed)) { _ in records = SessionArchive.shared.entries }
    }
}

#if SELF_ISLAND
private struct SelfWidgetCheck: View {
    @ScaledMetric(relativeTo: .subheadline) private var controlSide: CGFloat = 66
    @State private var widgets: [WidgetInfo]?
    @State private var controlAdded: Bool?
    @State private var hidden = false
    @State private var snapshot: WidgetSnapshot?
    @State private var previewReplied = false
    @State private var checkID = 0
    @State private var checking = false
    @State private var writeError: OSStatus = 0
    @State private var copiedToggle = false
    @AppStorage(PiPShortcutFeatureAccess.enabledKey) private var shortcutAccess = false

    private var signing: ControlSigning { ControlSigning.current }

    private var controlIssue: String {
        switch signing {
        case .hostMismatch: return L10n.text("主程序签名标识与包名不匹配", "App signing ID does not match its bundle ID")
        case .widgetMismatch: return L10n.text("组件签名标识与包名不匹配", "Widget signing ID does not match its bundle ID")
        case .differentTeams: return L10n.text("主程序和组件的签名团队不一致", "The app and widget were signed by different teams")
        case .noWidget: return L10n.text("未保留组件扩展", "The widget extension is missing")
        case .unknown: return L10n.text("未能核对控制中心签名", "Could not check Control Center signing")
        case .matching: return L10n.text("签名标识匹配", "Signing IDs match")
        }
    }

    private var controlUnavailable: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L10n.text("原生控制项已停用", "Native controls disabled"), systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold)).foregroundColor(.orange)
            Text(controlIssue)
            Text(L10n.text(
                "请移除控制中心里残留的旧开关和刷新按钮，旧时间不代表当前状态。重新签名时，请保留插件，并让主程序与组件的签名标识分别匹配各自的包名。",
                "Remove the old toggle and refresh control. Their cached values may be outdated. When signing again, keep the extension and match each signing ID to its own bundle ID."))
                .foregroundColor(.secondary)
            if PiPShortcutInstallLinks.hasRegisteredScheme {
                Divider()
                if !shortcutAccess {
                    Text(L10n.text("请先在更多设置中开启「快捷指令功能」。", "Enable Shortcuts in More first."))
                }
                Button {
                    UIPasteboard.general.string = PiPShortcutInstallLinks.fallbackURLString(for: .toggleHiddenWindow)
                    copiedToggle = true
                } label: {
                    Label(copiedToggle ? L10n.text("已复制切换链接", "Toggle link copied") : L10n.text("复制悬浮窗切换链接", "Copy overlay toggle link"),
                          systemImage: copiedToggle ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.medium)).frame(minHeight: 40)
                }
                Text(L10n.text(
                    "在「快捷指令」中新建「打开 URL」操作，粘贴链接，再将它添加到控制中心。点按可开启并隐藏或关闭悬浮窗，不显示运行状态。",
                    "Create a shortcut with Open URLs, paste the link and add it to Control Center. Tap to start hidden or stop. This shortcut does not show live status."))
                    .foregroundColor(.secondary)
            } else {
                Text(L10n.text("未检测到跳转链接，重签时请保留跳转选项。", "No app URL scheme detected. Keep URL schemes when signing."))
            }
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
        .padding(12).background(ToolSurface())
    }

    private var sharingText: String {
        if writeError != 0 {
            return L10n.text("主程序钥匙串写入失败", "Keychain write failed") + " (\(writeError))"
        }
        if snapshot != nil { return L10n.text("已验证数据共享", "Data sharing verified") }
        if checking { return L10n.text("等待组件读回", "Waiting for widget") }
        return L10n.text("尚未收到组件回执", "No widget reply yet")
    }

    @MainActor private func verifySharing() async {
        guard SelfSignedPolicy.widgetInstalled else { return }
        checking = true
        snapshot = nil
        previewReplied = false
        writeError = 0
        let sent = ProcessInfo.processInfo.systemUptime
        if #available(iOS 18.0, *), signing.allowsControl {
            NotificationCenter.default.post(name: .selfControlProbe, object: nil)
        }
        for attempt in 0...5 {
            let (value, error) = await PiPWidgetPublisher.checkSharing()
            guard !Task.isCancelled else { return }
            writeError = error
            if let value, error == 0 {
                snapshot = value
                if let proof = value.confirmedUptime {
                    previewReplied = proof >= sent && proof <= ProcessInfo.processInfo.systemUptime
                }
                break
            }
            if error != 0 || attempt == 5 { break }
            if attempt == 0 {
                PiPWidgetPublisher.reloadStatus()
            }
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
        }
        checking = false
    }
    private var title: String {
        hidden ? L10n.text("开启并隐藏", "Start & Hide") : L10n.text("开启悬浮窗", "Start PiP")
    }

    private func badge(_ added: Bool?) -> some View {
        let yes = added == true
        let label = added == nil ? L10n.text("未确认", "Unknown") :
            yes ? L10n.text("已添加", "Added") : L10n.text("未添加", "Not added")
        return HStack(spacing: 4) {
            Image(systemName: yes ? "checkmark.circle.fill" : "circle")
            Text(label).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption.weight(.medium))
        .foregroundColor(yes ? .green : .secondary)
        .padding(.vertical, 4)
        .frame(minHeight: 26)
        .accessibilityElement(children: .combine)
    }

    private func example(_ family: WidgetFamily, _ width: CGFloat, _ height: CGFloat) -> some View {
        let kind = WidgetSnapshot.kinds[hidden ? 1 : 0]
        let added = widgets?.contains { $0.kind == kind && $0.family == family }
        let small = family == .systemSmall
        return VStack(spacing: 8) {
            TimelineView(.explicit(previewDates)) { _ in
                let now = Date()
                let entry = ShortcutEntry(date: now, confirmed: snapshot?.confirmed,
                                          status: WidgetSnapshot.status(snapshot, at: now),
                                          hz: snapshot?.displayedHz(at: now))
                ShortcutFace(hidden: hidden, title: title, entry: entry, previewFamily: family)
            }
                .padding(small ? 14 : 0)
                .frame(width: width, height: height)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: small ? 24 : 12, style: .continuous))
            badge(added)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 3)
    }

    // SwiftUI advances the timer itself. Only its prefix and the validity boundaries need new views.
    private var previewDates: [Date] {
        guard let snapshot else { return [.now] }
        return snapshot.timeline(at: snapshot.confirmed).dates
    }

    private func update() {
        guard SelfSignedPolicy.widgetInstalled else { return }
        WidgetCenter.shared.getCurrentConfigurations { result in
            DispatchQueue.main.async { widgets = try? result.get() }
        }
        if #available(iOS 18.0, *), signing.allowsControl {
            Task { @MainActor in
                let controls = try? await ControlCenter.shared.currentControls()
                controlAdded = controls?.contains { $0.kind == WidgetSnapshot.controlKind }
            }
        }
    }

    private func heading(_ name: String) -> some View {
        Text(name).font(.system(size: 15, weight: .bold)).accessibilityAddTraits(.isHeader)
    }

    @available(iOS 18.0, *)
    private func controlFace(_ state: WidgetSnapshot.Status) -> some View {
        let label = state.controlLabel(proof: snapshot?.proofDate, language: L10n.usesChinese ? "zh-Hans" : "en")
        let on = previewReplied && state.isRunning
        // The active control sits on white even when the sheet uses dark glass.
        let tint = UIColor(state.controlTint).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let side = min(96, max(66, controlSide))
        let face = HStack(spacing: side * 0.12) {
            Image(systemName: label.symbol)
                .font(.system(size: side * 0.38, weight: .medium))
                .foregroundStyle(on ? Color(uiColor: tint) : .white)
                .frame(width: side * 0.54)
            VStack(alignment: .leading, spacing: 1) {
                Text(label.title).font(.system(size: side * 0.20, weight: .semibold))
                Text(label.caption).font(.system(size: side * 0.19, weight: .medium))
                    .monospacedDigit().opacity(0.52)
            }
            .foregroundStyle(on ? Color.black : Color.white)
            .lineLimit(1).minimumScaleFactor(0.78)
        }
        .padding(.leading, side * 0.22)
        .padding(.trailing, side * 0.10)
        .frame(width: side * 2.16, height: side, alignment: .leading)

        return Group {
            if on {
                face.background(.white.opacity(0.96), in: Capsule())
            } else if #available(iOS 26.0, *) {
                face.glassEffect(.clear.tint(.white.opacity(0.14)), in: Capsule())
            } else {
                face.background(.ultraThinMaterial, in: Capsule()).environment(\.colorScheme, .dark)
            }
        }
        .overlay(Capsule().strokeBorder(.white.opacity(0.24)))
        .accessibilityElement(children: .combine)
    }

    @available(iOS 16.0, *)
    private var lockExamples: some View {
        Group {
            example(.accessoryCircular, 72, 72)
            example(.accessoryRectangular, 154, 72)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Label(SelfSignedPolicy.widgetInstalled ? L10n.text("已检测到组件扩展", "Extension included") : L10n.text("未检测到组件扩展", "Extension not included"),
                      systemImage: SelfSignedPolicy.widgetInstalled ? "checkmark.circle" : "square.grid.2x2")
                    .font(.subheadline.weight(.semibold))
                if SelfSignedPolicy.widgetInstalled {
                    HStack {
                        Label(sharingText, systemImage: snapshot != nil ? "checkmark.shield.fill" : "key")
                            .font(.subheadline).foregroundColor(snapshot != nil ? .green : .secondary)
                        Spacer()
                        Button {
                            checkID += 1
                        } label: {
                            Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                        }.disabled(checking).accessibilityLabel(L10n.text("重新检查", "Check again"))
                    }
                    if !checking && snapshot == nil && writeError == 0 {
                        Text(L10n.text("添加组件并回到桌面后再检查。若仍未验证，请检查重签后的共享钥匙串权限。", "Add a widget, visit the Home Screen, then check again. If still unverified, check Keychain Sharing after signing."))
                            .font(.footnote).foregroundColor(.secondary)
                    }
                }
                if #available(iOS 18.0, *), !signing.allowsControl {
                    Label(L10n.text("控制中心已停用：", "Control Center disabled: ") + controlIssue,
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.medium)).foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Picker(L10n.text("组件样式", "Style"), selection: $hidden) {
                    Text(L10n.text("开启悬浮窗", "Start PiP")).tag(false)
                    Text(L10n.text("开启并隐藏", "Start & Hide")).tag(true)
                }.pickerStyle(.segmented)
            }
            .padding(12)
            .background(ToolSurface())

            heading(L10n.text("桌面", "Home Screen"))
            example(.systemSmall, 158, 158).frame(maxWidth: .infinity)
            if #available(iOS 16.0, *) {
                heading(L10n.text("锁屏", "Lock Screen"))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { lockExamples }.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 12) { lockExamples }
                }.frame(maxWidth: .infinity)
            }
            if #available(iOS 18.0, *) {
                heading(L10n.text("控制中心", "Control Center"))
                if !signing.allowsControl {
                    controlUnavailable
                } else {
                    VStack(spacing: 8) {
                        VStack(spacing: 10) {
                            Text(verbatim: "1×2").font(.caption.weight(.medium)).opacity(0.9)
                            TimelineView(.explicit(previewDates)) { _ in
                                let state = WidgetSnapshot.status(snapshot, at: Date(), control: true)
                                controlFace(state)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                        .foregroundStyle(.white)
                        .background {
                            GeometryReader { proxy in
                                Image("ControlBackdrop").resizable().scaledToFill()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                                    .scaleEffect(1.18).blur(radius: 14).overlay(Color.black.opacity(0.44))
                            }
                            .allowsHitTesting(false).accessibilityHidden(true)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                        badge(controlAdded)
                        Text(controlIssue + L10n.text("，此处为预览，不代表系统已刷新。", ". This preview does not confirm a system update."))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Text(L10n.text(
                        "控制中心刷新可能延迟，无法像桌面组件那样及时显示运行状态。控制项亮起时，只能根据「上次在线」显示的最后响应时间来判断。若 App 因系统资源紧张在后台被终止，这个时间可能仍会显示，并不代表悬浮窗还在运行。桌面和锁屏组件独立更新，不受此延迟影响。",
                        "Control Center updates may lag behind Home Screen widgets. When the control is lit, use “Last seen” to check when the overlay last responded. If the system closes the app in the background to free up resources, that time may still appear even though the overlay has stopped. Home Screen and Lock Screen widgets update independently and aren’t affected by this delay."
                    ))
                    .font(.footnote).foregroundStyle(.primary.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(L10n.text("签名时请保留组件扩展，并允许扩展访问主程序写入状态的钥匙串组。桌面和锁屏点击启动需开启「快捷指令功能」。", "Keep the widget extension and grant it access to the keychain group used by the app. Enable Shortcuts for Home and Lock Screen tap actions."))
                .font(.footnote).foregroundColor(.secondary)
        }
        .task(id: checkID) {
            update()
            await verifySharing()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in checkID += 1 }
    }
}

#endif

struct SelfSupportButtons: View {
    let compact: Bool
    let dismissPanels: () -> Void
    @State private var draft: FeedbackDraft?
    @State private var exportFailed = false
    @State private var exporting = false
    @State private var showOptions = false
    @State private var attachment: URL?

    var body: some View {
        SelfSupportButton(title: L10n.text("反馈和建议", compact ? "Feedback" : "Feedback & Support"), systemImage: "bubble.left.and.bubble.right") {
            dismissPanels()
            showOptions = true
        }
        .disabled(exporting)
        .confirmationDialog(L10n.text("反馈和建议", "Feedback & Support"), isPresented: $showOptions) {
            Button(L10n.text("发送日志", "Send Logs")) {
                prepareLog()
            }
            Button(L10n.text("建议反馈", "Feedback")) {
                let item = FeedbackDraft(attachment: nil)
                if !MFMailComposeViewController.canSendMail() {
                    var link = URLComponents()
                    link.scheme = "mailto"
                    link.path = FeedbackDraft.address
                    link.queryItems = [URLQueryItem(name: "subject", value: item.subject),
                                       URLQueryItem(name: "body", value: item.body)]
                    if let url = link.url {
                        UIApplication.shared.open(url) { sent in
                            if !sent { draft = item }
                        }
                        return
                    }
                }
                draft = item
            }
            Button(L10n.cancel, role: .cancel) {}
        }
            .sheet(item: $draft, onDismiss: {
                if let url = attachment { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                attachment = nil
            }) { item in FeedbackComposer(draft: item, close: { draft = nil }) }
            .alert(L10n.text("日志导出失败", "Could not export diagnostics"), isPresented: $exportFailed) { Button("OK") {} }
    }

    private func prepareLog() {
        guard !exporting else { return }
        exporting = true
        let text = DiagnosticsLogExporter.exportText()
        DispatchQueue.global(qos: .userInitiated).async {
            let url = try? DiagnosticsLogExporter.writeTextFile(text)
            DispatchQueue.main.async {
                exporting = false
                guard let url else { exportFailed = true; return }
                attachment = url
                draft = FeedbackDraft(attachment: url)
            }
        }
    }
}
