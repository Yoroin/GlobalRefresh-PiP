#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
release=false
if [[ "${1:-}" == --release ]]; then
    release=true
    shift
fi
variant=普通版
conditions="PIP_REFRESH_COMPARISON"
if [[ "${1:-}" == --no-widgets ]]; then shift; fi
if [[ "${1:-}" == --* ]]; then
    echo "This branch only builds the standard edition." >&2
    exit 2
fi
out="${1:?Pass an output directory}"
dd="${2:-$HOME/Library/Developer/Xcode/DerivedData/GRSelfStandard}"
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
pack
