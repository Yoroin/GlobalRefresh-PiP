#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
src=pip_swift/pip_swift
xcrun swiftc "$src/ControlSigning.swift" tests/control_signing.swift -o "$temp/signing"
"$temp/signing" "$@"
xcrun swiftc "$src/SessionArchive.swift" tests/self_history.swift -o "$temp/history"
"$temp/history"
xcrun swiftc "$src/WidgetSnapshot.swift" tests/widget_snapshot.swift -o "$temp/snapshot"
"$temp/snapshot"
xcrun swiftc -D SELF_ISLAND -D SELF_WIDGET "$src/IslandModel.swift" "$src/LiveNetworkCadence.swift" \
    tests/island_network.swift -o "$temp/network"
"$temp/network"
# Core Location does not expose authorizedWhenInUse on macOS.
xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios15.0-simulator" \
    -D SELF_ISLAND "$src/LiveLocationPolicy.swift" tests/self_location.swift -o "$temp/location"
if [[ -n "${GR_TEST_SIMULATOR_ID:-}" ]]; then
    xcrun simctl spawn "$GR_TEST_SIMULATOR_ID" "$temp/location"
else
    echo "Location compiled only. Set GR_TEST_SIMULATOR_ID to a booted iOS simulator to run it."
fi
