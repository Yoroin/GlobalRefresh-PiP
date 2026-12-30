#if SELF_ISLAND
import SwiftUI
import ActivityKit

enum Diagnostics {
    static func write(_ message: String) { AppDebugLogger.logRuntime(message) }
}

@MainActor
enum IslandActions {
    @available(iOS 17.0, *)
    static func run(_ action: IslandAction) async throws {
        let island = SelfIsland.shared
        if action == .stop {
            island.stop()
            await LiveSession.ending?.value
            return
        }
        guard SelfSignedPolicy.widgetInstalled, PiPShortcutFeatureAccess.isEnabled else {
            throw ShortcutUnavailable()
        }
        try await island.refreshFromIntent()
    }

    private struct ShortcutUnavailable: LocalizedError {
        var errorDescription: String? {
            L10n.text("请使用组件版并在高级设置中开启快捷指令功能。",
                      "Use the Widgets build and enable Shortcuts in Advanced Settings.")
        }
    }
}

@available(iOS 16.1, *)
final class SelfIsland: NSObject, ObservableObject {
    static let shared = SelfIsland()
    private static let enabledKey = "pip.self.island"
    let location = LiveNetworkLocation()
    @Published private(set) var enabled = false
    @Published private(set) var metric: LiveMetric = .preference
    @Published private(set) var error: String?
    var readHz: (() -> Int?)?
    var isSuspended: (() -> Bool)?
    var hiddenRateDemandChanged: ((Bool) -> Void)?
    var rateAvailabilityChanged: (() -> Void)?
    private var hidden = false
    private var samplingHidden = false
    private var ready = false
    private var foreground = false
    private var started: Date?
    private var timer: Timer?
    private var counters = ClockTraffic()
    private var latest: NetworkPoint?
    private var previous: MeterSnapshot?
    private var revision = 0

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(terminate),
                                               name: UIApplication.willTerminateNotification, object: nil)
    }

    @objc private func terminate() {
        guard enabled else { return }
        timer?.invalidate()
        location.stop()
        LiveSession.endOnExit(MeterSnapshot())
    }

    func appear() {
        foreground = UIApplication.shared.applicationState == .active
        guard foreground, SelfSignedPolicy.widgetInstalled else { return }
        if !enabled && UserDefaults.standard.bool(forKey: Self.enabledKey) { start() }
        if enabled { preferencesChanged() }
    }

    func background() {
        foreground = false
        if enabled { reconfigure() }
    }

    func overlayChanged(_ start: Date?, hidden: Bool = false) {
        started = start
        self.hidden = start != nil && hidden
        if enabled { reconfigure() }
    }

    func visibilityChanged(hidden: Bool) {
        guard started != nil, self.hidden != hidden else { return }
        self.hidden = hidden
        if enabled && metric.isRefresh { reconfigure() }
    }

    func suspensionChanged() {
        guard enabled, started != nil else { return }
        reconcileLocation()
        publish(force: true)
    }

    private func updateHiddenSampling() {
        let requested = enabled && started != nil && hidden && metric.isRefresh
        guard requested != samplingHidden else { return }
        samplingHidden = requested
        hiddenRateDemandChanged?(requested)
    }

    var currentHz: Int? {
        guard enabled, metric.isRefresh, started != nil, !hidden || samplingHidden else { return nil }
        return readHz?()
    }

    func recoverNetwork() {
        guard enabled, metric.isNetwork, started != nil else { return }
        if (latest?.date.timeIntervalSinceNow ?? -10) <= -3 {
            latest = nil
            counters = ClockTraffic()
            timer?.fireDate = Date(timeIntervalSinceNow: 1)
        }
        publish(force: true, recovering: true)
    }

    func preferencesChanged() {
        let selected = LiveMetric.preference
        metric = LiveMetric.choices.contains(selected) ? selected : .refresh
        if enabled { reconfigure() }
    }

    func select(_ option: LiveMetric) {
        UserDefaults.standard.set(option.rawValue, forKey: "meter.liveMetric")
        preferencesChanged()
    }

    func setEnabled(_ on: Bool) {
        if !on { stop(); return }
        guard !enabled, SelfSignedPolicy.widgetInstalled else { return }
        start()
        preferencesChanged()
    }

    private func start() {
        revision += 1
        error = nil
        enabled = true
        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        LiveSession.enable(location: location, ready: { [weak self] in
            self?.ready = true
            self?.reconcileLocation()
        }) { [weak self] error in
            self?.clear()
            self?.error = error
        }
    }

    func stop() {
        clear()
        LiveSession.stop()
    }

    private func clear() {
        revision += 1
        enabled = false
        updateHiddenSampling()
        ready = false
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        timer?.invalidate()
        timer = nil
        counters = ClockTraffic()
        latest = nil
        if previous?.hz != nil { rateAvailabilityChanged?() }
        previous = nil
        reconcileLocation()
    }

    private func reconcileLocation() {
        location.update(eligible: enabled && ready && metric.isNetwork,
                        foreground: foreground, hasPiP: started != nil && isSuspended?() != true)
    }

    // The clock advances in WidgetKit. No extra display link or synthetic Hz.
    private func reconfigure(fromIntent: Bool = false) {
        updateHiddenSampling()
        reconcileLocation()
        if !metric.isNetwork { counters = ClockTraffic(); latest = nil }
        timer?.invalidate()
        timer = nil
        let needsRate = metric.isRefresh && (!hidden || samplingHidden)
        let interval: TimeInterval = metric.isNetwork ? 1 : needsRate ? 2 : 40
        if metric.isNetwork || started != nil {
            let driver = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                self?.publish()
            }
            driver.tolerance = 0.05
            timer = driver
            RunLoop.main.add(driver, forMode: .common)
        }
        publish(force: true, fromIntent: fromIntent)
    }

    private func sample() {
        if let rate = counters.poll(CACurrentMediaTime(), minimumInterval: 0.85) {
            latest = NetworkPoint(date: Date(), up: rate.up, down: rate.down)
        }
    }

    var networkText: String? {
        guard enabled, metric.isNetwork, let latest, latest.date.timeIntervalSinceNow > -2 else { return nil }
        return ClockRate(up: latest.up, down: latest.down).text
    }

    private func publish(force: Bool = false, fromIntent: Bool = false, recovering: Bool = false) {
        guard enabled else { return }
        if metric.isNetwork { sample() }
        let point = latest.flatMap { $0.date.timeIntervalSinceNow > -3 ? [$0] : nil }
        let hz = currentHz
        let state = MeterSnapshot(started: started, suspended: started != nil && isSuspended?() == true,
                                  rates: hz.map { [$0] } ?? [], network: point, metric: metric)
        if !force, let previous, state.suspended == previous.suspended,
           state.hz == previous.hz, state.network == previous.network,
           state.captured.timeIntervalSince(previous.captured) < 40 { return }
        let availabilityChanged = (previous?.hz == nil) != (hz == nil)
        previous = state
        LiveSession.sync(state, fromIntent: fromIntent, recovering: recovering)
        if availabilityChanged { rateAvailabilityChanged?() }
    }

    @MainActor
    func refreshFromIntent() async throws {
        let version = revision
        await LiveSession.ending?.value
        try Task.checkCancellation()
        guard version == revision else { return }
        if metric.isNetwork {
            sample()
            if (latest?.date.timeIntervalSinceNow ?? -10) < -1.5 {
                try await Task.sleep(nanoseconds: 950_000_000)
            }
        }
        try Task.checkCancellation()
        guard revision == version else { return }
        if !enabled { start() }
        reconfigure(fromIntent: true)
        await LiveSession.delivery?.value
        guard LiveSession.activeID != nil else { throw IslandActionError() }
    }
}

@available(iOS 16.1, *)
struct SelfIslandSettings: View {
    @ObservedObject private var island = SelfIsland.shared
    @ObservedObject private var location = SelfIsland.shared.location

    private var locationStatus: String? {
        switch location.state {
        case .denied: return L10n.text("未获得定位权限", "Location access not granted")
        case .failed: return L10n.text("定位暂不可用，回到前台时会重试。", "Location is temporarily unavailable. Returning to the app will retry.")
        case .usingPiP: return L10n.text("悬浮窗运行期间暂停定位。若在后台关闭悬浮窗，请回到 App 恢复后台网速。", "Location pauses while the floating window is running. If you close it in the background, return to the app to resume background speed updates.")
        case .waiting: return L10n.text("回到前台后恢复", "Resumes in the foreground")
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle(isOn: Binding(get: { island.enabled }, set: island.setEnabled)) {
                Label(SelfTool.island.title, systemImage: "capsule")
            }
            Divider()
            HStack {
                Label(L10n.text("自定义显示", "Display"), systemImage: "slider.horizontal.3")
                Spacer(minLength: 4)
                Picker(SelfTool.island.title, selection: Binding(get: { island.metric }, set: island.select)) {
                    ForEach(LiveMetric.choices, id: \.self) { metric in
                        Text(metric.displayName).tag(metric)
                    }
                }.pickerStyle(.menu).labelsHidden()
            }
            if location.eligible {
                Divider()
                Toggle(isOn: Binding(get: { location.state.enabled }, set: location.setEnabled)) {
                    Label(L10n.text("后台网速", "Background Speed"), systemImage: "location")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("允许定位后，不开悬浮窗也能在后台更新网速，可能增加耗电。网速变化时约每 2 秒提交一次，实际显示时间由系统决定。撤销定位权限后自动关闭。",
                                   "Location access allows background speed updates without the overlay and may increase battery use. Changes are sent about every 2 seconds. iOS controls when they appear. Revoking access turns this option off."))
                    if let locationStatus { Text(locationStatus) }
                }
                .font(.footnote).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error = island.error {
                Text(error).font(.footnote).foregroundColor(.red)
            } else if island.metric.isRefresh {
                Text(L10n.text("检测刷新率需要开启悬浮窗。隐藏至 0.1 pt 时仍可检测。",
                               "Refresh rate monitoring requires a running floating window and works even when hidden at 0.1 pt."))
                    .font(.footnote).foregroundColor(.secondary)
            }
        }
        .onAppear { island.preferencesChanged() }
        .alert(L10n.text("后台网速未开启", "Background Speed is off"), isPresented: $location.showSettings) {
            Button(L10n.text("取消", "Cancel"), role: .cancel) {}
            Button(L10n.text("前往设置", "Open Settings")) { location.openSettings() }
        } message: {
            Text(L10n.text("请在系统设置的「位置」中选择「始终」或「使用 App 期间」。无需开启精确位置，取消不影响灵动岛。", "In Settings, select Location, then Always or While Using the App. Precise Location is not required. You can cancel and still use the Dynamic Island."))
        }
    }
}
#endif
