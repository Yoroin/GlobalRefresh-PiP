#!/bin/bash
# Run only on the staged app that will contain RefreshWidget.appex.
set -euo pipefail
app="${1:?Pass the staged app bundle}"
p="$app/Info.plist"
plutil -insert NSSupportsLiveActivities -bool YES "$p"
plutil -insert UIBackgroundModes.1 -string location "$p"
plutil -insert NSLocationDefaultAccuracyReduced -bool YES "$p"
add_location_text() {
    plutil -insert NSLocationWhenInUseUsageDescription -string "$2" "$1"
    plutil -insert NSLocationAlwaysAndWhenInUseUsageDescription -string "$2" "$1"
}
zh='开启后台网速后，GlobalRefresh 使用后台定位服务，尝试在没有悬浮窗时持续更新灵动岛网速。可能增加耗电，无需精确位置，不记录或上传坐标。'
en='When Background Speed is enabled, GlobalRefresh uses background location to keep the Dynamic Island network speed updated without a floating window. This may increase battery use. Precise location is not needed. Coordinates are never saved or uploaded.'
add_location_text "$p" "$zh"
add_location_text "$app/zh-Hans.lproj/InfoPlist.strings" "$zh"
add_location_text "$app/en.lproj/InfoPlist.strings" "$en"
for action in StartIslandIntent RefreshIslandIntent StopIslandIntent; do
    grep -aFq "$action" "$app/Metadata.appintents/extract.actionsdata"
done
