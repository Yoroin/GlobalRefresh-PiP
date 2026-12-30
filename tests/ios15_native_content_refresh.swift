// The shell harness appends the actual production start/stop/tick methods below.
import CoreGraphics
struct CAFrameRateRange: Equatable {
    let minimum: Float
    let maximum: Float
    let preferred: Float
    static let `default` = CAFrameRateRange(minimum: 0, maximum: 0, preferred: 0)
}
final class CADisplayLink: NSObject {
    static var created = 0
    var preferredFramesPerSecond = 0
    var preferredFrameRateRange = CAFrameRateRange.default
    var timestamp: Double = 1
    var invalidated = false
    var added = false
    init(target: AnyObject, selector: Selector) { Self.created += 1 }
    func add(to: RunLoop, forMode: RunLoop.Mode) { added = true }
    func invalidate() { invalidated = true }
}
enum UIScreen {
    final class Screen { var maximumFramesPerSecond = 120 }
    static let main = Screen()
}
enum AppDebugLogger {
    static func log(_ text: String) {}
    static func logCritical(_ text: String) {}
    static func logRuntime(_ text: String) {}
}
enum DiagnosticsRuntimeState { static func recordUserAction(_ message: String) {} }
final class PlayerClock {
    func publish(hz: Int?, traffic: String?, timestamp: Double) {
        preconditionFailure("The native route must not drive PlayerLayer")
    }
}
final class ContentLayer {
    var redraws = 0
    func setNeedsDisplay() { redraws += 1 }
}
enum UIApplication {
    enum State { case background, active }
    final class App { var applicationState = State.background }
    static let shared = App()
}
final class ContentView {
    var currentHz: Int?
    func updateTraffic() -> String? { nil }
    var observations = 0
    var renders = 0
    var changed = true
    func observe(_ link: CADisplayLink, background: Bool) -> Bool {
        precondition(background)
        observations += 1
        return changed
    }
    func render(at date: Date) { renders += 1 }
    func logDetectionWindow(at time: Double) {}
    var layer = ContentLayer()
    var bounds = CGRect(x: 0, y: 0, width: 300, height: 0.1)
    var window: NSObject? = NSObject()
    var redraws = 0
    func setNeedsDisplay() { redraws += 1 }
}
final class PiPController { var isPictureInPictureActive = true }
enum NativeContentTests {
    static func testLiveSwitch() {
        typealias Trial = PiPRefreshRequestTrial
        let vc = ViewController()
        let controller = vc.pipController, host = vc.customView, start = vc.pipRuntimeStartedAt
        let token = NotificationCenter.default.addObserver(forName: Trial.didChangeNotification,
                                                          object: nil, queue: nil) { _ in
            vc.handleRefreshRequestTrialChanged()
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let defaults = Trial.Preset.version112.configuration
        let legacy = Trial.Preset.version110Fix.configuration
        let strict = Trial.Configuration(background: .explicit120, content: .fps120)
        for hidden in [false, true] {
            vc.isPiPVisuallyHidden = hidden
            vc.shouldRenderClockMode = !hidden
            vc.shouldRunPiPContentUpdates = !hidden
            for _ in 0..<10 {
                precondition(vc.applyRefreshComparisonConfiguration(defaults))
                let link = vc.nativeContentDisplayLink!
                precondition(vc.clockRenderTimer == nil && link.preferredFramesPerSecond == 30)
                precondition(vc.applyRefreshComparisonConfiguration(strict))
                precondition(vc.nativeContentDisplayLink === link && link.preferredFrameRateRange.preferred == 120)
                precondition(vc.applyRefreshComparisonConfiguration(defaults))
                precondition(vc.nativeContentDisplayLink === link && link.preferredFrameRateRange == .default)
                precondition(link.preferredFramesPerSecond == 30 && !Trial.background120)
                precondition(vc.applyRefreshComparisonConfiguration(legacy))
                precondition(link.invalidated && vc.nativeContentDisplayLink == nil && Trial.background120)
                precondition((vc.clockRenderTimer != nil) == !hidden)
                let renders = host!.redraws
                vc.updateNativeContent(link)
                precondition(host!.redraws == renders, "Queued ticks from retired links must be ignored")
                precondition(vc.pipController === controller && vc.customView === host)
                precondition(vc.pipRuntimeStartedAt == start && vc.isRefreshRequestTrialEligible)
            }
        }
        vc.detectionOnly = true
        precondition(vc.applyRefreshComparisonConfiguration(strict))
        precondition(vc.nativeContentDisplayLink == nil && vc.clockRenderTimer == nil)
        vc.detectionOnly = false
        vc.isStoppingPiP = true
        vc.isPiPTransitioning = true
        precondition(vc.applyRefreshComparisonConfiguration(defaults))
        precondition(vc.nativeContentDisplayLink == nil && vc.isStoppingPiP)
        vc.isStoppingPiP = false
        vc.isPiPTransitioning = false
        vc.wantsPiPActive = false
        vc.pipController = nil
        precondition(vc.applyRefreshComparisonConfiguration(strict))
        precondition(vc.nativeContentDisplayLink == nil && vc.pipController == nil)
        print("PASS: 80 live preset changes keep PiP, host and timer origin, reset strict ranges, ignore retired ticks and respect idle/detection/closing")
    }

    static func testDetectionDriver() {
        let vc = ViewController()
        let driver = CADisplayLink(target: vc, selector: #selector(ViewController.NativeContentTarget.tick(_:)))
        let originalCount = CADisplayLink.created
        let clock = vc.clockOverlayView!
        vc.shouldRenderClockMode = true
        vc.observeRefreshDriver(driver)
        precondition(clock.observations == 0)
        vc.detectionOnly = true
        for _ in 0..<3 {
            driver.timestamp += 1.0 / 60
            vc.observeRefreshDriver(driver)
        }
        precondition(clock.observations == 3 && clock.renders == 3)
        clock.changed = false
        vc.observeRefreshDriver(driver)
        precondition(clock.observations == 4 && clock.renders == 3)
        vc.shouldRenderClockMode = false
        vc.observeRefreshDriver(driver)
        vc.shouldRenderClockMode = true
        vc.visibilityProtectedDataUnavailable = true
        vc.observeRefreshDriver(driver)
        vc.visibilityProtectedDataUnavailable = false
        vc.isPiPSuspendedAtSide = true
        vc.observeRefreshDriver(driver)
        vc.isPiPSuspendedAtSide = false
        vc.detectionOnly = false
        vc.observeRefreshDriver(driver)
        precondition(clock.observations == 4 && CADisplayLink.created == originalCount)
        print("PASS: detection uses the shared driver, renders tier changes immediately and skips hidden/suspended/locked PiP")
    }
    static func run() {
        let keys = [PiPRefreshRequestTrial.background120Key, PiPRefreshRequestTrial.content120Key, PiPRefreshRequestTrial.content60Key, PiPRefreshRequestTrial.legacyContentKey, PiPRefreshRequestTrial.baselineMigrationKey, PiPRefreshRequestTrial.backgroundModeKey]
        let defaults = UserDefaults.standard
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        keys.forEach { defaults.removeObject(forKey: $0) }
        precondition(!PiPRefreshRequestTrial.background120 && !PiPRefreshRequestTrial.content120)
        precondition(PiPRefreshRequestTrial.baselineContentFPS == 30)
        defaults.set(true, forKey: PiPRefreshRequestTrial.content60Key)
        PiPRefreshRequestTrial.migrateDefaultBaselineIfNeeded()
        precondition(PiPRefreshRequestTrial.baselineContentFPS == 30, "The beta4 upgrade restores baseline30 once")
        defaults.set(true, forKey: PiPRefreshRequestTrial.content60Key)
        PiPRefreshRequestTrial.migrateDefaultBaselineIfNeeded()
        precondition(PiPRefreshRequestTrial.baselineContentFPS == 60, "Later user selections must persist")
        keys.forEach { defaults.removeObject(forKey: $0) }
        for major in 14...29 {
            for player in [false, true] {
                for pipOnly in [false, true] {
                    precondition(PiPNativeContentRefreshPolicy.supports(systemMajorVersion: major, isPlayerLayer: player, isPiPOnly: pipOnly) == ((15...27).contains(major) && !player && pipOnly))
                }
            }
        }
        precondition(PiPNativeContentRefreshPolicy.framesPerSecond == 30)
        let controller = ViewController()
        controller.pipController?.isPictureInPictureActive = false
        controller.updateNativeContentRefresh()
        precondition(controller.nativeContentDisplayLink == nil, "No content link before actual native startup")
        controller.pipController?.isPictureInPictureActive = true
        controller.updateNativeContentRefresh()
        let link = controller.nativeContentDisplayLink!
        precondition(link.preferredFramesPerSecond == 30 && link.added)
        controller.updateNativeContentRefresh()
        precondition(controller.nativeContentDisplayLink === link && CADisplayLink.created == 1)
        for maximum in [60, 120] {
            UIScreen.main.maximumFramesPerSecond = maximum
            for background in [false, true] {
                defaults.set((background ? PiPRefreshRequestTrial.BackgroundMode.explicit120 : .systemDefault).rawValue,
                             forKey: PiPRefreshRequestTrial.backgroundModeKey)
                precondition(PiPRefreshRequestTrial.requestsBackground120(eligible: true) == background)
                precondition(!PiPRefreshRequestTrial.requestsBackground120(eligible: false))
                for content120 in [false, true] {
                    defaults.set(content120, forKey: PiPRefreshRequestTrial.content120Key)
                    for content60 in [false, true] {
                        defaults.set(content60, forKey: PiPRefreshRequestTrial.content60Key)
                        controller.updateNativeContentRefresh()
                        precondition(controller.nativeContentDisplayLink === link && CADisplayLink.created == 1)
                        if content120 {
                            let target = Float(min(120, maximum))
                            precondition(link.preferredFrameRateRange == CAFrameRateRange(minimum: target, maximum: target, preferred: target))
                        } else {
                            precondition(link.preferredFrameRateRange == .default, "Disabling content120 must clear the previous strict range")
                            precondition(link.preferredFramesPerSecond == min(content60 ? 60 : 30, maximum))
                        }
                    }
                }
            }
        }
        keys.forEach { defaults.removeObject(forKey: $0) }
        UIScreen.main.maximumFramesPerSecond = 120
        controller.updateNativeContentRefresh()
        precondition(link.preferredFramesPerSecond == 30 && link.preferredFrameRateRange == .default)
        print("PASS: independent background/content120 switches and 30/60 baseline; all combinations capped by hardware, live changes reuse one link, OFF clears strict120")
        controller.isPiPVisuallyHidden = true
        controller.isPiPSuspendedAtSide = true
        controller.updateNativeContent(link)
        precondition(controller.customView!.redraws == 1 && controller.customView!.layer.redraws == 1)
        precondition(!link.invalidated)
        controller.isPiPVisuallyHidden = false
        controller.isPiPSuspendedAtSide = false
        controller.updateNativeContent(link)
        precondition(controller.textView!.redraws == 1 && !link.invalidated)
        controller.updateNativeContent(link)
        precondition(controller.textView!.redraws == 2)
        controller.shouldRenderClockMode = true
        controller.updateNativeContent(link)
        precondition(controller.clockUpdates == 1 && controller.textView!.redraws == 2)
        controller.shouldPauseContentRefreshForVisibilityTrial = true
        let redrawsBeforePause = controller.customView!.redraws
        controller.updateNativeContent(link)
        precondition(link.invalidated && controller.nativeContentDisplayLink == nil)
        precondition(controller.customView!.redraws == redrawsBeforePause, "Paused content must not redraw on a queued tick")
        controller.updateNativeContentRefresh()
        precondition(controller.nativeContentDisplayLink == nil, "Hidden/locked state must not recreate the link")
        controller.shouldPauseContentRefreshForVisibilityTrial = false
        controller.updateNativeContentRefresh()
        let resumed = controller.nativeContentDisplayLink!
        precondition(resumed !== link && !resumed.invalidated, "Visible content resumes with one fresh link")
        controller.updateNativeContentRefresh()
        precondition(controller.nativeContentDisplayLink === resumed)
        controller.usesIOS15NativeContentRefresh = false
        controller.updateNativeContent(resumed)
        precondition(resumed.invalidated && controller.nativeContentDisplayLink == nil)
        controller.usesIOS15NativeContentRefresh = true
        controller.shouldRenderClockMode = false
        UIScreen.main.maximumFramesPerSecond = 20
        controller.updateNativeContentRefresh()
        let capped = controller.nativeContentDisplayLink!
        precondition(capped.preferredFramesPerSecond == 20)
        controller.wantsPiPActive = false
        controller.updateNativeContent(capped)
        precondition(capped.invalidated && controller.nativeContentDisplayLink == nil)
        controller.wantsPiPActive = true
        controller.isStoppingPiP = true
        controller.updateNativeContentRefresh()
        precondition(controller.nativeContentDisplayLink == nil)
        controller.isStoppingPiP = false
        controller.customView = nil
        controller.updateNativeContentRefresh()
        precondition(controller.nativeContentDisplayLink == nil)
        controller.stopNativeContentRefresh()
        print("PASS: actual native content methods request up to30fps, retain baseline behavior when trial is off, pause without queued redraw/restart, resume one link, and stop on route/policy/close/host loss")

        controller.customView = ContentView()
        controller.shouldRunPiPContentUpdates = true
        PiPRefreshRequestTrial.select(PiPRefreshRequestTrial.Preset.version110Fix.configuration)
        controller.updateNativeContentRefresh()
        precondition(controller.clockRenderTimer == nil && controller.nativeContentDisplayLink == nil)
        controller.shouldRenderClockMode = true
        controller.updateNativeContentRefresh()
        precondition(controller.clockRenderTimer != nil)
        controller.shouldRunPiPContentUpdates = false
        controller.updateNativeContentRefresh()
        precondition(controller.clockRenderTimer == nil && controller.nativeContentDisplayLink == nil)
        PiPRefreshRequestTrial.select(PiPRefreshRequestTrial.Configuration(background: .systemDefault, content: .fps60))
        UIScreen.main.maximumFramesPerSecond = 120
        controller.updateNativeContentRefresh()
        precondition(controller.nativeContentDisplayLink?.preferredFramesPerSecond == 60)
        let savedLink = controller.nativeContentDisplayLink!
        controller.detectionOnly = true
        controller.stopNativeContentRefresh()
        let previous = controller.customView!.redraws
        controller.updateNativeContent(savedLink)
        controller.updateNativeContentRefresh()
        precondition(controller.nativeContentDisplayLink == nil && savedLink.invalidated)
        precondition(controller.customView!.redraws == previous && controller.detectionChecks == 1)
        controller.detectionOnly = false
        controller.updateNativeContentRefresh()
        precondition(controller.nativeContentDisplayLink?.preferredFramesPerSecond == 60)
        print("PASS: detection blocks content driver, ignores queued frames and restores the saved request")
        print("PASS: legacy selection uses only the visible clock, hidden content stays stopped, and custom selection restores one 60fps link")
        testDetectionDriver()
        testLiveSwitch()
    }
}
final class ViewController {
    var playerClock: PlayerClock?
    var playerClockSource: String?
    var playerClockVisible = false
    var playerLayerActivityDisplayLink: CADisplayLink?
    var isPiPTransitioning = false
    var pipRuntimeStartedAt: Date? = Date()
    var detectionObserver: CADisplayLink?
    var visibilityProtectedDataUnavailable = false
    var observedStashedOrUnderLock: Bool?
    var lastDetectionTick = 0.0
    var shouldPreviewPiPHeightLive = true
    var detectionOnly = false
    var detectionChecks = 0
    func updateDetectionObserver() { detectionChecks += 1 }
    func stopDetectionObserver() {}
    func checkWidgetRecovery(frameTime: Double) {}
    var usesIOS15NativeContentRefresh = true
    var usesLegacyTrialContent: Bool { usesIOS15NativeContentRefresh && PiPRefreshRequestTrial.contentMode == .legacy }
    var shouldRunPiPContentUpdates = false
    var clockRenderTimer: NSObject?
    var shouldPauseContentRefreshForVisibilityTrial = false
    var wantsPiPActive = true
    var isStoppingPiP = false
    var pipController: PiPController? = PiPController()
    var customView: ContentView? = ContentView()
    var textView: ContentView? = ContentView()
    var clockOverlayView: ContentView? = ContentView()
    var isPiPVisuallyHidden = false
    var isPiPSuspendedAtSide = false
    var shouldRenderClockMode = false
    var isContentExtremeModeEnabled = false
    var nativeContentDisplayLink: CADisplayLink?
    var nativeContentLastLogTimestamp: Double?
    var nativeContentTickCount = 0
    var clockUpdates = 0
    final class NativeContentTarget: NSObject {
        @objc func tick(_ link: CADisplayLink) {}
    }
    let nativeContentTarget = NativeContentTarget()
    func startClockTimerIfNeeded() { clockRenderTimer = NSObject() }
    func stopClockTimer() { clockRenderTimer = nil }
    func renderInlineClock() { clockUpdates += 1 }
