#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$ROOT/pip_swift/pip_swift/VersionViewController.swift"
PLIST="$ROOT/pip_swift/pip_swift/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
LATEST="$(awk '/static var latest: AppChangelogSection/ { latest=1; print; next }
    latest && /static var version/ { exit }
    latest { print }' "$SOURCE")"
rg -qF "version: versionTitle(\"${VERSION}\")" <<< "$LATEST"
rg -qF 'Text(AppChangelogCatalog.versionTitle(L10n.versionDisplay))' "$ROOT/pip_swift/pip_swift/PiPViews.swift"
rg -qF 'version: L10n.text("1.1.1（26.10.9）"' "$SOURCE"
rg -qF 'let showsUpgradePreview = AppChangelogCatalog.latest.showsUpgradePreview' "$SOURCE"
rg -qF 'makeSection(section: AppChangelogCatalog.version112)' "$SOURCE"
rg -qF 'makeSection(section: AppChangelogCatalog.version113)' "$SOURCE"
if rg -q 'makeSection\(section: AppChangelogCatalog\.beta' "$SOURCE"; then exit 1; fi
rg -qF '优化 上次关闭时间 显示逻辑' "$SOURCE"
PREVIEW="$(sed -n '/private struct PiPUpgradePreviewState/,/final class LatestChangelogViewController/p' "$SOURCE")"
! rg -q 'CADisplayLink|AVAudio|AVPictureInPicture|startPictureInPicture|Timer\(' <<< "$PREVIEW"
rg -qF 'UIAccessibility.isReduceMotionEnabled' <<< "$PREVIEW"
rg -qF 'UIApplication.willResignActiveNotification' <<< "$PREVIEW"
rg -qF 'NotificationCenter.default.removeObserver(self)' <<< "$PREVIEW"
rg -qF 'playback.stop()' <<< "$PREVIEW"
rg -qF 'LaunchPiPTutorialStage(elapsed: elapsed, showsCoexistence: true)' <<< "$PREVIEW"
rg -qF 'paused: !playback.isRunning' <<< "$PREVIEW"
rg -qF 'finishWorkItem?.cancel()' <<< "$PREVIEW"
rg -qF 'var showsCoexistence: Bool = false' "$ROOT/pip_swift/pip_swift/GlobalRefresh2LaunchCelebration.swift"
rg -qF 'addChangelogHeading(title, to: items)' "$SOURCE"
rg -qF 'addChangelogHeading(title, to: itemStack)' "$SOURCE"
rg -qF 'makeSection(section: AppChangelogCatalog.version111)' "$SOURCE"
rg -qF 'makeSection(version: section.version, items: section.displayItems, headings: section.headings)' "$SOURCE"
rg -qF 'items.systemLayoutSizeFitting(' "$SOURCE"
rg -qF 'buttons.axis = showsUpgradePreview ? .horizontal : .vertical' "$SOURCE"
! rg -qF 'showsUpgradePreview ? 740' "$SOURCE"
CHANGELOG="$(sed -n '/final class ChangelogViewController:/,/private final class UpdateAvailableViewController:/p' "$SOURCE")"
rg -qF 'make.leading.trailing.equalTo(contentView).inset(24)' <<< "$CHANGELOG"
rg -qF 'make.leading.trailing.equalTo(contentView)' <<< "$CHANGELOG"
rg -qF 'scrollView.contentInsetAdjustmentBehavior = .never' <<< "$CHANGELOG"
! rg -qF 'make.leading.trailing.bottom.equalTo(contentView.safeAreaLayoutGuide)' <<< "$CHANGELOG"
FAQ="$(sed -n '/private final class FAQViewController:/,$p' "$SOURCE")"
rg -qF 'make.leading.trailing.equalTo(contentView).inset(24)' <<< "$FAQ"
rg -qF 'scrollView.contentInsetAdjustmentBehavior = .never' <<< "$FAQ"
! rg -qF 'make.leading.trailing.bottom.equalTo(contentView.safeAreaLayoutGuide)' <<< "$FAQ"
! rg -qF 'make.leading.trailing.equalTo(contentView.safeAreaLayoutGuide).inset(24)' "$ROOT/pip_swift/pip_swift/ViewController.swift"
rg -qF 'segment(4.2, 5.2)' "$ROOT/pip_swift/pip_swift/GlobalRefresh2LaunchCelebration.swift"
rg -qF 'segment(7.15, 8.5)' "$ROOT/pip_swift/pip_swift/GlobalRefresh2LaunchCelebration.swift"
rg -qF 'upgradePreview?.stopPreview()' "$SOURCE"
! rg -qF 'items.addArrangedSubview(scope)' "$SOURCE"
TEMP="$(mktemp -d /tmp/pip-upgrade-playback.XXXXXX)"
trap 'rm -rf "$TEMP"' EXIT
awk '/^struct AppChangelogSection / { copy=1 }
     /^    static var version110Fix:/ { print "}"; exit }
     copy { print }' "$SOURCE" > "$TEMP/changelog.swift"
cat >> "$TEMP/changelog.swift" <<'SWIFT'
enum L10n {
    static var english = false
    static func text(_ zh: String, _ en: String) -> String { english ? en : zh }
}
let fix = AppChangelogCatalog.latest
let latest = AppChangelogCatalog.version113
let stable = AppChangelogCatalog.version112
precondition(!fix.showsUpgradePreview && fix.displayItems == fix.items)
precondition(fix.items.suffix(2).first?.contains("检查更新") == true)
precondition(fix.items.last?.contains("跳过本次更新") == true)
#if SELF_ISLAND
precondition(fix.items.count == 4 && fix.items[0].contains("灵动岛") && fix.items[1].contains("0.1 pt"))
precondition(fix.version == "1.1.3fix组件版（27.1.1）")
precondition(AppChangelogCatalog.versionTitle("1.1.3") == "1.1.3组件版")
precondition(latest.version == "1.1.3组件版（26.12.31）")
#else
precondition(fix.items.count == 2 && !fix.items.contains { $0.contains("灵动岛") })
precondition(fix.version == "1.1.3fix（27.1.1）")
precondition(AppChangelogCatalog.versionTitle("1.1.3") == "1.1.3")
precondition(latest.version == "1.1.3（26.12.31）")
#endif
precondition(!latest.showsUpgradePreview)
precondition(latest.displayItems == latest.items)
precondition(!latest.displayItems.contains { $0.hasPrefix("*") })
precondition(latest.items.first == "首页新增「刷新策略」，支持在 1.1.0fix 和 1.1.2 两套预设之间切换。两套预设均支持悬浮窗共存，并保留了对无法熄屏问题的修复。")
precondition(latest.items[1] == "重构首页修改悬浮窗样式，可自定义时间、秒数、毫秒及上下行网速的显示。")
let keywords = ["1.1.0fix 和 1.1.2", "毫秒及上下行网速", "100 次", "夸克网盘", "0.1 pt", "插件 App 和跳转", "灵动岛及锁屏实时活动"]
precondition(latest.headings == [5: "需要安装组件版（较为繁琐）"])
precondition(latest.items.count == keywords.count)
for (item, token) in zip(latest.items, keywords) {
    precondition(item.contains(token))
}
L10n.english = true
let translated = AppChangelogCatalog.version113
let translatedFix = AppChangelogCatalog.latest
precondition(translatedFix.items.count == fix.items.count)
precondition(translatedFix.items.suffix(2).first?.contains("updates") == true)
precondition(translatedFix.items.last?.lowercased().contains("skip") == true)
#if SELF_ISLAND
precondition(translatedFix.items[0].contains("Dynamic Island") && translatedFix.items[1].contains("0.1 pt"))
precondition(translatedFix.version == "1.1.3fix Widget Edition (2027.1.1)")
precondition(translated.version == "1.1.3 Widget Edition (2026.12.31)")
#else
precondition(!translatedFix.items.contains { $0.contains("Dynamic Island") })
precondition(translatedFix.version == "1.1.3fix (2027.1.1)")
precondition(translated.version == "1.1.3 (2026.12.31)")
#endif
precondition(translated.items.count == latest.items.count)
precondition(translated.items.allSatisfy { !$0.isEmpty && !$0.contains("beta") })
precondition(translated.items[0].contains("Home tab"))
precondition(translated.headings[5]?.contains("widget edition") == true)
precondition(translated.items[5].contains("extensions") && translated.items[5].contains("URL schemes"))
L10n.english = false
precondition(stable.displayItems.map { $0.hasPrefix("* ") } == [true, true] + Array(repeating: false, count: 7))
precondition(stable.displayItems.contains("新增当前 App 的运存和线程数显示"))
precondition(AppChangelogCatalog.version111.displayItems.filter { $0.hasPrefix("* ") }.count == 3)
SWIFT
xcrun swift "$TEMP/changelog.swift"
xcrun swift -D PIP_REFRESH_COMPARISON "$TEMP/changelog.swift"
xcrun swift -D PIP_REFRESH_COMPARISON -D SELF_ISLAND "$TEMP/changelog.swift"
printf 'import Foundation\nimport Combine\n' > "$TEMP/playback.swift"
awk '/^private struct PiPUpgradePreviewState/ { copy=1 }
     /^private struct PiPUpgradeTutorialPreview/ { exit }
     copy { sub(/^private /, ""); print }' "$SOURCE" >> "$TEMP/playback.swift"
xcrun swiftc "$TEMP/playback.swift" "$ROOT/tests/upgrade_playback.swift" -o "$TEMP/playback-tests"
"$TEMP/playback-tests"
echo 'PASS: formal release history only, isolated preview and animation lifecycle'
