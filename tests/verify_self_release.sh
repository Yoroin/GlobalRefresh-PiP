#!/bin/bash
# Verify the final archive, not just the unsigned Xcode output.
set -euo pipefail
out="${1:?Pass the release directory}"
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
get() { plutil -extract "$2" raw -o - "$1"; }
plist="$root/pip_swift/pip_swift/Info.plist"
version=$(get "$plist" CFBundleShortVersionString)
build=$(get "$plist" CFBundleVersion)
[[ "$build" =~ ^[0-9]{10}$ ]]
id=com.yoroin.globalrefresh
variant="${2:-组件版}"
[[ "$variant" == 组件版 ]]
file="$out/GlobalRefresh_${version}_${build}_${variant}.ipa"
files=("$out"/*.ipa)
[[ ${#files[@]} -eq 1 && "${files[0]}" == "$file" && -f "$file" ]]
echo "Checking $(basename "$file")"
unzip -tq "$file"
python3 "$root/tests/test_release_ipa_icons.py" "$file"
dest="$tmp/Release"
ditto -x -k "$file" "$dest"
app="$dest/Payload/pip_swift.app"
info="$app/Info.plist"
[[ $(get "$info" CFBundleIdentifier) == "$id" ]]
if [[ "$version" != *beta* && $(get "$info" DefaultDebugModeEnabled) != false ]]; then
    echo "Release IPA must default to basic diagnostics." >&2
    exit 1
fi
[[ $(get "$info" CFBundleURLTypes.0.CFBundleURLSchemes.0) == globalrefresh ]]
[[ -x "$app/Frameworks/SnapKit.framework/SnapKit" ]]
[[ -z $(find "$dest" \( -name '*.mobileprovision' -o -name '*.p12' -o -name '*.p8' -o -name '*.dSYM' -o -name '.git' \) -print) ]]
bundles=("$app")
actions="$app/Metadata.appintents/extract.actionsdata"
for intent in StartFloatingWindowIntent HideFloatingWindowIntent StartAndHideFloatingWindowIntent; do
    [[ $(get "$actions" "actions.$intent.identifier") == "$intent" ]]
done
if [[ "$variant" == 普通版 ]]; then
    [[ ! -e "$app/PlugIns" && -z $(find "$app" -name '*.appex' -print) ]]
    [[ $(get "$info" UIBackgroundModes.0) == audio && $(get "$info" UIBackgroundModes) == 1 ]]
    [[ $(get "$actions" actions) == 3 ]]
    for p in "$info" "$app/en.lproj/InfoPlist.strings" "$app/zh-Hans.lproj/InfoPlist.strings"; do
        plutil -lint "$p"
        if plutil -p "$p" | grep -E 'NSLocation|NSSupportsLiveActivities'; then exit 1; fi
    done
else
    for intent in StartIslandIntent RefreshIslandIntent StopIslandIntent; do
        [[ $(get "$actions" "actions.$intent.identifier") == "$intent" ]]
    done
    ext="$app/PlugIns/RefreshWidget.appex"
    bundles+=("$ext")
    python3 "$root/tests/verify_control_bundle.py" "$app"
    xcrun swiftc "$root/pip_swift/pip_swift/ControlSigning.swift" "$root/tests/control_signing.swift" -o "$tmp/signing"
    "$tmp/signing" "$app"
    [[ $(get "$info" NSSupportsLiveActivities) == true ]]
    [[ $(get "$info" UIBackgroundModes.1) == location ]]
    for p in "$info" "$app/en.lproj/InfoPlist.strings" "$app/zh-Hans.lproj/InfoPlist.strings"; do
        [[ -n $(get "$p" NSLocationWhenInUseUsageDescription) && -n $(get "$p" NSLocationAlwaysAndWhenInUseUsageDescription) ]]
    done
    [[ $(get "$ext/Info.plist" CFBundleIdentifier) == "$id.widget" ]]
fi
for bundle in "${bundles[@]}"; do
    p="$bundle/Info.plist"
    bin="$bundle/$(get "$p" CFBundleExecutable)"
    [[ -x "$bin" && $(get "$p" CFBundleVersion) == "$build" && $(get "$p" CFBundleShortVersionString) == "$version" ]]
    [[ $(get "$p" MinimumOSVersion) == 15.0 ]]
    imports=$(xcrun dyld_info -imports "$bin" | xcrun swift-demangle)
    grep -Fq 'Foundation.Date.timeIntervalSince(' <<< "$imports"
    if grep -E 'Foundation\.Date\.(>=|<=) infix' <<< "$imports"; then exit 1; fi
    if [[ "$variant" == 普通版 ]]; then
        if codesign -d --entitlements - --xml "$bundle" 2>/dev/null | grep -F 'keychain-access-groups'; then exit 1; fi
        continue
    fi
    codesign --verify --deep --strict "$bundle"
    codesign -d --entitlements - --xml "$bundle" > "$tmp/signed.plist"
    [[ $(get "$tmp/signed.plist" application-identifier) == "0000000000.$(get "$p" CFBundleIdentifier)" ]]
    [[ $(get "$tmp/signed.plist" keychain-access-groups.0) == "0000000000.$id" ]]
done
echo "PASS: $variant IPA, bundle layout, build numbers, intents, location and legacy Date imports"
