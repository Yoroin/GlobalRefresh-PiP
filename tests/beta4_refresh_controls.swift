import Foundation

struct CAFrameRateRange {
    let minimum: Float
    let maximum: Float
    let preferred: Float
    static let `default` = CAFrameRateRange(minimum: 0, maximum: 0, preferred: 0)
}
final class CADisplayLink {
    var preferredFrameRateRange = CAFrameRateRange.default
    var preferredFramesPerSecond = 0
}
enum AppDebugLogger { static func logRuntime(_ message: String) {} }
enum DiagnosticsRuntimeState { static func recordUserAction(_ message: String) {} }

func runBeta4RefreshTests() {
    let defaults = UserDefaults.standard
    let keys = [PiPRefreshRequestTrial.background120Key, PiPRefreshRequestTrial.content120Key,
                PiPRefreshRequestTrial.content60Key, PiPRefreshRequestTrial.baselineMigrationKey,
                PiPRefreshRequestTrial.legacyContentKey,
                PiPRefreshRequestTrial.backgroundModeKey, PiPRefreshRequestTrial.releaseBaselineMigrationKey,
                "beta3.test.unrelated"]
    defer { keys.forEach { defaults.removeObject(forKey: $0) } }
    defaults.removeObject(forKey: PiPRefreshRequestTrial.releaseBaselineMigrationKey)
    for background in [false, true] {
        for content in [false, true] {
            for sixty in [false, true] {
                defaults.removeObject(forKey: PiPRefreshRequestTrial.baselineMigrationKey)
                defaults.set(background, forKey: PiPRefreshRequestTrial.background120Key)
                defaults.set(content, forKey: PiPRefreshRequestTrial.content120Key)
                defaults.set(sixty, forKey: PiPRefreshRequestTrial.content60Key)
                defaults.set("preserved", forKey: "beta3.test.unrelated")
                PiPRefreshRequestTrial.migrateDefaultBaselineIfNeeded()
                precondition(!PiPRefreshRequestTrial.background120)
                precondition(!PiPRefreshRequestTrial.content120)
                precondition(PiPRefreshRequestTrial.baselineContentFPS == 30)
                precondition(defaults.string(forKey: "beta3.test.unrelated") == "preserved")
                let link = CADisplayLink()
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
                PiPRefreshRequestTrial.configureContent(link, maximumFPS: 120)
                precondition(link.preferredFramesPerSecond == 30)
                precondition(link.preferredFrameRateRange.maximum == 0)
                precondition(!PiPRefreshRequestTrial.requestsBackground120(eligible: true))
                PiPRefreshRequestTrial.migrateDefaultBaselineIfNeeded()
                precondition(PiPRefreshRequestTrial.baselineContentFPS == 30)
            }
        }
    }
    precondition(String(format: "%.0f MB", 42.6) == "43 MB")
    for mode in PiPRefreshRequestTrial.BackgroundMode.allCases {
        for fps in [30, 60] {
            for content120 in [false, true] {
                PiPRefreshRequestTrial.select(background: mode, contentFPS: fps, content120: content120)
                precondition(PiPRefreshRequestTrial.backgroundMode == mode)
                precondition(PiPRefreshRequestTrial.baselineContentFPS == fps)
                precondition(PiPRefreshRequestTrial.requestsBackground120(eligible: true) == (mode == .explicit120))
                precondition(!PiPRefreshRequestTrial.requestsBackground120(eligible: false))
                for eligible in [false, true] {
                    for background in [false, true] {
                        for visibility in [false, true] {
                            precondition(PiPRefreshRequestTrial.shouldPauseBackgroundDriver(
                                eligible: eligible, isBackground: background, visibilityPause: visibility
                            ) == (eligible && background && visibility && mode == .visibilityPaused))
                        }
                    }
                }
                for maximum in [60, 120] {
                    let link = CADisplayLink()
                    PiPRefreshRequestTrial.configureContent(link, maximumFPS: maximum)
                    if content120 {
                        precondition(link.preferredFrameRateRange.preferred == Float(min(120, maximum)))
                    } else {
                        precondition(link.preferredFramesPerSecond == min(fps, maximum))
                        precondition(link.preferredFrameRateRange.maximum == 0)
                    }
                }
                PiPRefreshRequestTrial.migrateDefaultBaselineIfNeeded()
                precondition(PiPRefreshRequestTrial.backgroundMode == mode, "Existing beta4 selection must survive startup")
            }
        }
    }
    PiPRefreshRequestTrial.select(background: .systemDefault, contentFPS: 60, content120: true)
    let restoredLink = CADisplayLink()
    PiPRefreshRequestTrial.configureContent(restoredLink, maximumFPS: 120)
    PiPRefreshRequestTrial.select(background: .systemDefault, contentFPS: 60)
    PiPRefreshRequestTrial.configureContent(restoredLink, maximumFPS: 120)
    precondition(restoredLink.preferredFrameRateRange.maximum == 0 && restoredLink.preferredFramesPerSecond == 60)
    PiPRefreshRequestTrial.select(background: .explicit120, contentFPS: 60, content120: true)
    PiPRefreshRequestTrial.migrateDefaultBaselineIfNeeded(isReleaseBuild: true)
    precondition(PiPRefreshRequestTrial.backgroundMode == .visibilityPaused && !PiPRefreshRequestTrial.background120)
    precondition(!PiPRefreshRequestTrial.content120 && PiPRefreshRequestTrial.baselineContentFPS == 30)
    precondition(defaults.string(forKey: "beta3.test.unrelated") == "preserved")
    precondition(defaults.bool(forKey: PiPRefreshRequestTrial.releaseBaselineMigrationKey))
    PiPRefreshRequestTrial.select(background: .systemDefault, contentFPS: 30)
    PiPRefreshRequestTrial.migrateDefaultBaselineIfNeeded(isReleaseBuild: true)
    precondition(PiPRefreshRequestTrial.backgroundMode == .systemDefault, "Release migration must only run once")

    typealias Trial = PiPRefreshRequestTrial
    let old = Trial.Preset.version110Fix.configuration
    let current = Trial.Configuration(background: .systemDefault, content: .fps60)
    let stable = Trial.Preset.version112.configuration
    precondition(old == .init(background: .explicit120, content: .legacy))
    precondition(current == .init(background: .systemDefault, content: .fps60))
    precondition(stable == .init(background: .systemDefault, content: .fps30))
    precondition(Trial.Preset.allCases == [.version110Fix, .version112])
    for background in Trial.BackgroundMode.allCases {
        for content in Trial.ContentMode.allCases {
            let settings = Trial.Configuration(background: background, content: content)
            Trial.select(settings)
            Trial.migrateDefaultBaselineIfNeeded()
            precondition(Trial.backgroundMode == background && Trial.contentMode == content)
            let exact: Trial.Preset? = settings == old ? .version110Fix : settings == stable ? .version112 : nil
            precondition(Trial.Preset.matching(settings) == exact)
            precondition(Trial.Preset.version110Fix.title == "1.1.0fix" && Trial.Preset.version112.title == "1.1.2")
            let suggestion = Trial.Preset.suggested(for: settings)
            precondition(suggestion == (background == .explicit120 ? .version110Fix : .version112))
            precondition((settings == suggestion.configuration) == (settings == old || settings == stable))
            precondition(Trial.backgroundMode == background && Trial.contentMode == content,
                         "Suggesting a preset must not modify a saved beta configuration")
            precondition(Trial.requestsBackground120(eligible: true) == (background == .explicit120))
            precondition(!Trial.requestsBackground120(eligible: false))
        }
    }
    let harness = RefreshComparisonSwitchHarness()
    Trial.select(old)
    let token = NotificationCenter.default.addObserver(forName: Trial.didChangeNotification,
                                                        object: nil, queue: nil) { _ in
        harness.observed.append(.init(background: Trial.backgroundMode, content: Trial.contentMode))
    }
    defer { NotificationCenter.default.removeObserver(token) }
    for config in [current, stable, old] {
        precondition(harness.applyRefreshComparisonConfiguration(config))
    }
    precondition(harness.observed == [current, stable, old], "Only publish complete settings, once per Apply")
    harness.isPiPTransitioning = true
    precondition(!harness.applyRefreshComparisonConfiguration(current))
    precondition(harness.observed.count == 3 && Trial.backgroundMode == old.background)
    harness.isStoppingPiP = true
    precondition(harness.applyRefreshComparisonConfiguration(current))
    precondition(harness.observed.last == current && harness.isStoppingPiP)
    harness.usesIOS15NativeContentRefresh = false
    precondition(!harness.applyRefreshComparisonConfiguration(old))
    precondition(harness.observed.count == 4 && Trial.backgroundMode == current.background)
    print("PASS: only two presets, old content and background combinations remain untouched before Apply")
    print("PASS: one complete change per apply, startup guarded, save while closing, unsupported route rejected")
}

final class RefreshComparisonSwitchHarness {
    var usesIOS15NativeContentRefresh = true
    var isPiPTransitioning = false
    var isStoppingPiP = false
    var observed: [PiPRefreshRequestTrial.Configuration] = []
