#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMP="$(mktemp -d /tmp/pip-page-refresh.XXXXXX)"
trap 'rm -rf "$TEMP"' EXIT
printf 'import Foundation\n' > "$TEMP/preference.swift"
awk '/^enum DemoFrameRatePreference / { copy=1 }
     /^enum FrameRatePreference / { exit }
     copy' "$ROOT/pip_swift/pip_swift/FrameRateTestTabBarController.swift" >> "$TEMP/preference.swift"
printf '\nenum ForegroundRefreshHarness {\nstatic var usesIOS15NativeContentRefresh = false\nstatic var requestsTrialBackground120 = false\n' >> "$TEMP/preference.swift"
awk '/^    private func configureRefreshDriver\(/ { copy=1; sub("private func", "static func") }
     copy { print }
     copy && /^    }/ { exit }' "$ROOT/pip_swift/pip_swift/MainTabBarController.swift" >> "$TEMP/preference.swift"
printf '}\n' >> "$TEMP/preference.swift"
printf '\nfinal class TrialDriverHarness {\n    var link = CADisplayLink()\n    func startRefreshDriver() { link = CADisplayLink(); ForegroundRefreshHarness.configureRefreshDriver(link) }\n' >> "$TEMP/preference.swift"
sed -n '/^    @objc private func handleTrialBackgroundChange()/,/^    }/p; /^    @objc private func handleAppDidEnterBackground()/,/^    }/p' "$ROOT/pip_swift/pip_swift/MainTabBarController.swift" |
    sed 's/@objc private func/func/' >> "$TEMP/preference.swift"
printf '}\n' >> "$TEMP/preference.swift"
for reference in 'v1.0.9 Legacy109' 'v1.1.0fix Legacy110Fix'; do
    read -r revision name <<< "$reference"
    printf '\nenum %sMain {\n' "$name" >> "$TEMP/preference.swift"
    git -C "$ROOT" show "$revision:pip_swift/pip_swift/MainTabBarController.swift" |
        awk '/^    private func configureRefreshDriver\(/ { copy=1; sub("private func", "static func") }
             copy { print }
             copy && /^    }/ { exit }' >> "$TEMP/preference.swift"
    printf '}\nstruct %sPage {\nlet targetFrameRate: Int\n' "$name" >> "$TEMP/preference.swift"
    git -C "$ROOT" show "$revision:pip_swift/pip_swift/FrameRateTestTabBarController.swift" |
        awk '/^private struct FrameRateDriverView/ { driver=1 }
             driver && /^    private func configure\(/ { copy=1; sub("private func", "func") }
             copy { print }
             copy && /^    }/ { exit }' >> "$TEMP/preference.swift"
    printf '}\n' >> "$TEMP/preference.swift"
done
xcrun swiftc "$TEMP/preference.swift" "$ROOT/tests/page_refresh_isolation.swift" -o "$TEMP/test"
"$TEMP/test"
reject() { if rg -q "$1" "$2"; then echo "Unexpected $1 in $2" >&2; exit 1; fi; }
awk '/^[[:space:]]*#if PIP_REFRESH_COMPARISON/ { skip=1; next }
     skip && /^[[:space:]]*#endif/ { skip=0; next }
     !skip' "$ROOT/pip_swift/pip_swift/ViewController.swift" > "$TEMP/controller.swift"
rg -q 'detectionOnly = !DemoFrameRatePreference.isHighRefreshEnabled' "$TEMP/controller.swift"
rg -q 'if !DemoFrameRatePreference.isHighRefreshEnabled, UIApplication.shared.applicationState != .active' "$ROOT/pip_swift/pip_swift/MainTabBarController.swift"
sed -n '/private func updateDetectionObserver()/,/private func updateNativeContentRefresh()/p' "$TEMP/controller.swift" > "$TEMP/passive.swift"
rg -q 'guard canObserveDetection' "$TEMP/passive.swift"
rg -Fq 'guard tierChanged || link.timestamp - lastDetectionTick' "$TEMP/passive.swift"
rg -Fq 'clockOverlayView.render(at: Date())' "$TEMP/passive.swift"
rg -Fq 'UIApplication.shared.applicationState == .background' "$TEMP/passive.swift"
rg -Fq 'observer.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: maximum, preferred: 0)' "$TEMP/passive.swift"
test "$(rg -c 'preferredFrameRateRange' "$TEMP/passive.swift")" = 1
reject 'setNeedsDisplay|preferredFramesPerSecond|configureContent|preferred: (maximum|120)' "$TEMP/passive.swift"
reject 'PiPHiddenReferenceMode.preferenceKey|PiPCoexistenceExperiment.preferenceKey' "$ROOT/pip_swift/pip_swift/PiPViews.swift"
printf 'PASS: Detection observer allows an adaptive range with no fixed rate or forced redraw; retired controls remain absent\n'
for file in MainTabBarController.swift GlobalRefresh2LaunchCelebration.swift; do
    rg -q 'DemoFrameRatePreference.configureForegroundRequest' "$ROOT/pip_swift/pip_swift/$file"
done
rg -Fq 'TimelineView(.animation(minimumInterval: 1.0 / (isHighRefreshEnabled ? 120.0 : 80.0), paused: false))' "$ROOT/pip_swift/pip_swift/FrameRateTestTabBarController.swift"
rg -q 'targetFrameRate: isHighRefreshEnabled \? 120 : \(isScrollActive \? 80 : 60\)' "$ROOT/pip_swift/pip_swift/FrameRateTestTabBarController.swift"
rg -q 'let requestedFrameRate = DemoFrameRatePreference.isHighRefreshEnabled' "$ROOT/pip_swift/pip_swift/FrameRateTestTabBarController.swift"
reject 'guard UIApplication.shared.applicationState != .active \|\| selectedIndex != 1' "$ROOT/pip_swift/pip_swift/MainTabBarController.swift"
printf 'PASS: foreground requests at most 80 Hz when off; PiP in detection mode only observes\n'
rg -q 'contentFramesPerSecond = 30' "$ROOT/pip_swift/pip_swift/PiPCoexistenceExperiment.swift"
rg -q 'link.preferredFramesPerSecond = min\(PiPHiddenReferenceOptions.contentFramesPerSecond, UIScreen.main.maximumFramesPerSecond\)' "$ROOT/pip_swift/pip_swift/PiPCoexistenceExperiment.swift"
printf 'PASS: legacy render fallback retains up to30fps; native trial content baseline is checked separately\n'
rg -q 'let clockOverlay = ClockOverlayView\(\)' "$ROOT/pip_swift/pip_swift/PiPCoexistenceExperiment.swift"
test "$(rg -c 'CADisplayLink\(target:' "$ROOT/pip_swift/pip_swift/PiPCoexistenceExperiment.swift")" = 1
sed -n '/^final class PiPHiddenReferenceRenderView/,/^final class PiPCoexistenceExperiment/p' "$ROOT/pip_swift/pip_swift/PiPCoexistenceExperiment.swift" > "$TEMP/render.swift"
rg -q 'let clockOverlay = ClockOverlayView' "$TEMP/render.swift"
reject 'configureForClockRefreshRate|preferredFrameRateRange|Timer\(' "$TEMP/render.swift"
printf 'PASS: clock reuses the original white overlay and one content link without a second clock refresh request\n'
