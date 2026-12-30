#!/bin/bash
# Create a Quark copy from a verified GitHub asset without re-signing it.
set -euo pipefail
ipa="${1:?Pass a verified release IPA}"
out="${2:?Pass a separate directory for drive uploads}"
file="${ipa##*/}"
[[ "$file" =~ ^GlobalRefresh_([A-Za-z0-9.-]+)_([0-9]{10})_(普通版|组件版)\.ipa$ ]] || {
    echo "Unexpected GitHub IPA name: $file" >&2
    exit 2
}
version="${BASH_REMATCH[1]}"
build="${BASH_REMATCH[2]}"
edition="${BASH_REMATCH[3]}"
stamp=$(date -j -f '%Y%m%d' "${build:0:8}" '+%y.%m.%d')
[[ "${stamp//./}" == "${build:2:6}" ]] || exit 2
if [[ "$edition" == 组件版 ]]; then edition='组件版（自签要求较高）'; fi
mkdir -p "$out"
dest="$out/全局高刷_${version}_${stamp}_${edition}.ipa"
if [[ -e "$dest" || -L "$dest" ]]; then
    echo "Drive file already exists; choose an empty folder: $dest" >&2
    exit 1
fi
cp -n "$ipa" "$dest"
cmp "$ipa" "$dest"
echo "Verified: $dest"
