#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMP="$(mktemp -d /tmp/pip-beta4-controls.XXXXXX)"
trap 'rm -rf "$TEMP"' EXIT
cp "$ROOT/tests/beta4_refresh_controls.swift" "$TEMP/main.swift"
awk '/^    private func applyRefreshComparisonConfiguration\(/ { copy=1; sub("private func", "func") }
     copy { print }
     copy && /^    }/ { exit }' "$ROOT/pip_swift/pip_swift/ViewController.swift" >> "$TEMP/main.swift"
printf '}\n' >> "$TEMP/main.swift"
awk '/^enum PiPRefreshRequestTrial / { copy=1 } /^enum PiPVisibilityRefreshPolicy / { exit } copy' \
    "$ROOT/pip_swift/pip_swift/PiPCoexistenceExperiment.swift" >> "$TEMP/main.swift"
printf '\nrunBeta4RefreshTests()\n' >> "$TEMP/main.swift"
xcrun swiftc "$TEMP/main.swift" -o "$TEMP/test"
"$TEMP/test"
mkdir "$TEMP/beta"
sed -n '/^func runBeta4RefreshTests()/q; p' "$ROOT/tests/beta4_refresh_controls.swift" > "$TEMP/beta/main.swift"
awk '/^enum PiPRefreshRequestTrial / { copy=1 } /^enum PiPVisibilityRefreshPolicy / { exit } copy' \
    "$ROOT/pip_swift/pip_swift/PiPCoexistenceExperiment.swift" >> "$TEMP/beta/main.swift"
cat >> "$TEMP/beta/main.swift" <<'SWIFT'
typealias Trial = PiPRefreshRequestTrial
let defaults = UserDefaults.standard
let keys = [Trial.backgroundModeKey, Trial.baselineMigrationKey, Trial.content60Key,
            Trial.background120Key, Trial.content120Key, Trial.legacyContentKey]
let oldValues = keys.map { defaults.object(forKey: $0) }
func checkBuildWithoutHiddenPause() {
    defer {
        for (key, value) in zip(keys, oldValues) { defaults.set(value, forKey: key) }
    }
    keys.forEach { defaults.removeObject(forKey: $0) }
    precondition(Trial.BackgroundMode.allCases == [.systemDefault, .explicit120])
    precondition(Trial.BackgroundMode(rawValue: "visibilityPaused") == nil)
    Trial.migrateDefaultBaselineIfNeeded()
    precondition(Trial.backgroundMode == .systemDefault && Trial.baselineContentFPS == 30)
    precondition(Trial.Preset.suggested(for: .init(background: Trial.backgroundMode, content: Trial.contentMode)) == .version112)
    Trial.select(Trial.Configuration(background: .systemDefault, content: .fps60))
    Trial.migrateDefaultBaselineIfNeeded()
    let previous = Trial.Configuration(background: Trial.backgroundMode, content: Trial.contentMode)
    precondition(Trial.Preset.suggested(for: previous) == .version112 && Trial.contentMode == .fps60)
    precondition(Trial.Preset.allCases == [.version110Fix, .version112])
    defaults.set(true, forKey: Trial.content60Key)
    defaults.set("visibilityPaused", forKey: Trial.backgroundModeKey)
    Trial.migrateDefaultBaselineIfNeeded()
    precondition(defaults.string(forKey: Trial.backgroundModeKey) == "systemDefault")
    precondition(Trial.contentMode == .fps60, "Retiring the old background mode must not change saved content")
    defaults.set("legacyFrameRate", forKey: Trial.backgroundModeKey)
    Trial.migrateDefaultBaselineIfNeeded()
    precondition(defaults.string(forKey: Trial.backgroundModeKey) == "explicit120")
    precondition(Trial.requestsBackground120(eligible: true) && Trial.contentMode == .fps60)
    for background in Trial.BackgroundMode.allCases {
        Trial.select(.init(background: background, content: .fps60))
        precondition(!Trial.shouldPauseBackgroundDriver(eligible: true, isBackground: true, visibilityPause: true))
    }
    print("PASS: comparison build removes the pause mode, migrates old settings and never pauses this background driver for visibility")
}
checkBuildWithoutHiddenPause()
SWIFT
xcrun swiftc -D PIP_REFRESH_COMPARISON "$TEMP/beta/main.swift" -o "$TEMP/beta/test"
"$TEMP/beta/test"
python3 - "$ROOT/pip_swift/pip_swift/PiPViews.swift" <<'PY'
from pathlib import Path
import re
import sys
view_path = Path(sys.argv[1])
source = view_path.read_text()
assert source.count('private var refreshRequestTrialMenu:') == 1
assert len(re.findall(r'^\s*refreshRequestTrialMenu\s*$', source, flags=re.M)) == 1
assert re.search(r'#if PIP_REFRESH_COMPARISON\s+refreshRequestTrialMenu\s+#endif', source)
project = view_path.parent.parent / 'pip_swift.xcodeproj' / 'project.pbxproj'
assert 'PIP_REFRESH_COMPARISON' not in project.read_text(), 'The comparison menu must stay hidden in default builds'
assert 'Preset.version111' not in source
assert 'Preset.custom' not in source and 'isManuallyEditingRefreshPreset' not in source
assert 'State(initialValue: .suggested(for: saved))' in source
stats = source.split('private struct PiPLiveProcessStatsView:', 1)[1].split('private struct PiPRuntimeText:', 1)[0]
assert 'HStack(spacing: 10)' in stats and 'VStack(' not in stats
assert '%.0f MB' in stats and '%.1f MB' not in stats
assert '.lineLimit(1)' in stats and '.minimumScaleFactor(' in stats
driver = Path(sys.argv[1]).with_name('MainTabBarController.swift').read_text()
assert 'PiPRefreshRequestTrial.shouldPauseBackgroundDriver(' in driver
assert 'background driver RUNNING:' in driver and 'background driver APPLIED: stopped' in driver
assert 'PiPRefreshRequestTrial.requestsBackground120(' in driver
assert driver.index('refreshDisplayLink?.invalidate()', driver.index('private func startRefreshDriver')) < driver.index('CADisplayLink(target:', driver.index('private func startRefreshDriver'))
controller = view_path.with_name('ViewController.swift').read_text()
native = controller.split('private func updateNativeContentRefresh()', 1)[1].split('private func stopNativeContentRefresh()', 1)[0]
assert native.index('if usesLegacyTrialContent') < native.index('let link = CADisplayLink')
assert 'stopNativeContentRefresh()' in native and 'startClockTimerIfNeeded()' in native and 'startDisplayLinks()' not in native
panel = source.split('final class PiPRefreshComparisonViewController:', 1)[1].split('private struct SettingsGearButton:', 1)[0]
assert 'applyLegacyGlassSheetBackground()' in panel
assert all(x not in panel for x in ('当前生效', '自定义', 'requestRow(', '内容渲染', '后台渲染"', '待应用', 'runtime.content'))
assert 'Picker(' not in panel and panel.count('presetRow(.') == 2
assert 'presetRow(.version110Fix)' in panel and 'presetRow(.version112)' in panel
assert '当前档位：' in panel and 'Preset.matching(savedConfiguration)' in panel and '旧版配置' in panel
row = panel.split('private func presetRow(', 1)[1].split('var body:', 1)[0]
assert 'selectedPreset = preset' in row and 'onSelect(' not in row and 'savedConfiguration =' not in row
assert 'checkmark.circle.fill' in row and 'isSelected' in row and 'contentShape(Rectangle())' in row
apply = panel.split('private func applyRefreshTrial()', 1)[1].split('private var currentTitle', 1)[0]
assert apply.index('guard onSelect(configuration)') < apply.index('savedConfiguration = configuration')
assert '常看 B 站建议先用 1.1.2' in panel and '1.1.0fix：' not in panel and '1.1.2：' not in panel
assert '隐藏时暂停' not in panel and 'case .visibilityPaused:' not in panel
assert 'UIPasteboard' not in panel and '恢复默认' not in panel
warning = panel.split('if selectedPreset == .version110Fix {', 1)[1].split('点「应用」', 1)[0]
assert 'B 站弹幕' in warning and '锁 60 帧的游戏' in warning and '检测帧率的软件也会持续显示 120。' in warning
assert 'UIColor(red:' in warning and '.foregroundColor' in warning
assert '滑动优先' not in row and '日常使用' not in row and row.count('Image(systemName:') == 1
assert panel.count('onSelect(') == 1 and 'selectedPreset.configuration != savedConfiguration' in panel
assert 'Button(action: applyRefreshTrial)' in panel and 'Text(L10n.text("应用", "Apply"))' in panel
assert 'guard onSelect(configuration)' in panel and '.disabled(!canApply)' in panel
assert '无需重开悬浮窗' in panel and '配置已保存，下次开启悬浮窗时生效。' in panel
assert 'Apply stops' not in panel and '重新开启' not in panel
assert 'selector: #selector(handleRefreshRequestTrialChanged), name: PiPRefreshRequestTrial.didChangeNotification' in controller
assert re.search(r'selector: #selector\(handleTrialBackgroundChange\),\s*name: PiPRefreshRequestTrial.didChangeNotification', driver)
assert 'sheet.invalidateDetents()' in panel and 'onHeightChange(proxy.size.height)' in panel
assert 'currentConfiguration' not in panel and 'comparisonFrame' not in panel
assert '.buttonStyle(.borderedProminent)' in panel
assert 'comparisonBlue' not in panel and 'comparisonTeal' not in panel
assert '.background(Color(UIColor.secondarySystemGroupedBackground)' in panel
assert '.foregroundColor(.secondary)' not in panel
assert '旧版自动' not in panel and 'runtime.legacyContentLabel' not in panel
assert '旧版跟随' not in panel and 'case .legacyFrameRate:' not in panel
assert 'panel.configureStrategySheet()' in controller
assert 'comparisonBackgroundReport' not in driver
print('PASS: Home comparison is opt-in; two presets only, changes require Apply; legacy content does not start the new link')
PY
