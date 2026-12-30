#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
release=false
if [[ "${1:-}" == --release ]]; then
    release=true
    shift
fi
variant=组件版
conditions="PIP_REFRESH_COMPARISON SELF_ISLAND"
if [[ "${1:-}" == --widgets ]]; then shift; fi
if [[ "${1:-}" == --* ]]; then
    echo "This branch only builds the widget beta." >&2
    exit 2
fi
out="${1:?Pass an output directory}"
dd="${2:-$HOME/Library/Developer/Xcode/DerivedData/GRSelfWidgetBeta}"
mkdir -p "$out"
if $release && [[ -n "$(ls -A "$out")" ]]; then
    echo "Use an empty release directory: $out" >&2
    exit 1
fi
xcodebuild -quiet -workspace pip_swift/pip_swift.xcworkspace -scheme pip_swift \
    -configuration Release -destination generic/platform=iOS -derivedDataPath "$dd" \
    -jobs 5 COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$conditions" build
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
app="$stage/Payload/pip_swift.app"
ditto "$dd/Build/Products/Release-iphoneos/pip_swift.app" "$app"
test -x "$app/pip_swift"
test -x "$app/Frameworks/SnapKit.framework/SnapKit"
test ! -d "$app/PlugIns"
plutil -convert xml1 "$app/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Info.plist")
id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
test "$id" = com.yoroin.globalrefresh
pack() {
    # Both packages share one build. The suffix distinguishes their downloads.
    local path="$out/GlobalRefresh_${version}_${build}_${variant}.ipa"
    test ! -e "$path" || { echo "Already exists: $path"; exit 1; }
    ditto -c -k --norsrc --keepParent "$stage/Payload" "$path"
    if $release; then
        bash tests/verify_self_release.sh "$out" "$variant"
        (
            cd "$out"
            shasum -a 256 GlobalRefresh_*.ipa > SHA256SUMS
            shasum -a 256 -c SHA256SUMS
        )
        if [[ -n "${GR_DRIVE_DIR:-}" ]]; then
            bash tools/export-drive-ipa.sh "$path" "$GR_DRIVE_DIR"
        fi
    else
        unzip -tq "$path"
        python3 tests/test_release_ipa_icons.py "$path"
    fi
}
bash tools/configure-widget-island.sh "$app"
widget="$app/PlugIns/RefreshWidget.appex"
mkdir -p "$widget"
widgetSources=(pip_swift/RefreshWidget/RefreshWidget.swift pip_swift/pip_swift/WidgetSnapshot.swift
    pip_swift/pip_swift/ControlSigning.swift pip_swift/pip_swift/IslandModel.swift pip_swift/RefreshWidget/IslandViews.swift)
xcrun --sdk iphoneos swiftc -target arm64-apple-ios15.0 -parse-as-library \
    -application-extension -D SELF_WIDGET -O -whole-module-optimization -module-name RefreshWidget "${widgetSources[@]}" \
    -emit-const-values -Xfrontend -const-gather-protocols-file \
    -Xfrontend "$dd/Build/Intermediates.noindex/pip_swift.build/Release-iphoneos/pip_swift.build/Objects-normal/arm64/pip_swift_const_extract_protocols.json" \
    -framework UIKit -Xlinker -e -Xlinker _NSExtensionMain \
    -Xlinker -rpath -Xlinker @executable_path/../../Frameworks -o "$widget/RefreshWidget"
# WidgetKit needs the extension bootstrap before the Swift @main entry point.
xcrun nm -u "$widget/RefreshWidget" | grep -E '(^|[[:space:]])_NSExtensionMain$' >/dev/null
p="$widget/Info.plist"
plutil -create xml1 "$p"
for key in CFBundleVersion CFBundleShortVersionString MinimumOSVersion DTPlatformName DTSDKName \
    DTSDKBuild DTPlatformVersion DTPlatformBuild DTXcode DTXcodeBuild DTCompiler; do
    plutil -insert "$key" -string "$(plutil -extract "$key" raw "$app/Info.plist")" "$p"
done
plutil -insert CFBundleIdentifier -string "$id.widget" "$p"
plutil -insert CFBundleDisplayName -string GlobalRefresh "$p"
plutil -insert CFBundleName -string RefreshWidget "$p"
plutil -insert CFBundlePackageType -string 'XPC!' "$p"
plutil -insert CFBundleExecutable -string RefreshWidget "$p"
plutil -insert CFBundleSupportedPlatforms -json '["iPhoneOS"]' "$p"
plutil -insert UIDeviceFamily -json '[1,2]' "$p"
plutil -insert NSExtension -json '{"NSExtensionPointIdentifier":"com.apple.widgetkit-extension"}' "$p"
plutil -lint "$p"
# This extension is built outside Xcode; generate its App Intent metadata too.
mv "$widget/RefreshWidget.swiftconstvalues" "$stage/RefreshWidget.swiftconstvalues"
printf '%s\n' "$stage/RefreshWidget.swiftconstvalues" > "$stage/values.list"
printf '%s\n' "${widgetSources[@]/#/$PWD/}" > "$stage/sources.list"
xcrun appintentsmetadataprocessor --output "$widget" \
    --toolchain-dir "$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain" --module-name RefreshWidget \
    --sdk-root "$(xcrun --sdk iphoneos --show-sdk-path)" --xcode-version "$(xcodebuild -version | awk '/Build version/{print $3}')" \
    --platform-family iOS --deployment-target 15.0 --target-triple arm64-apple-ios15.0 \
    --source-file-list "$stage/sources.list" --swift-const-vals-list "$stage/values.list" --deployment-aware-processing --force
python3 tests/verify_control_bundle.py "$app"

# Ad hoc signatures carry the shared-group template only. A re-signer must
# replace the placeholder prefix and sign both targets with its own profiles.
prefix=0000000000
codesign --force --sign - --timestamp=none "$app/Frameworks/SnapKit.framework"
for bundle in "$widget" "$app"; do
    identifier=$(plutil -extract CFBundleIdentifier raw "$bundle/Info.plist")
    ent="$stage/$identifier.plist"
    plutil -create xml1 "$ent"
    plutil -insert application-identifier -string "$prefix.$identifier" "$ent"
    plutil -insert keychain-access-groups -json "[\"$prefix.$id\"]" "$ent"
    codesign --force --sign - --timestamp=none --generate-entitlement-der --entitlements "$ent" "$bundle"
    codesign --verify --strict "$bundle"
    codesign -d --entitlements - --xml "$bundle" > "$stage/signed.plist"
    test "$(plutil -extract keychain-access-groups.0 raw "$stage/signed.plist")" = "$prefix.$id"
done
codesign --verify --strict --deep "$app"
pack
