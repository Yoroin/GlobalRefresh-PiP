#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:?Pass an empty output directory}"
sim="${GR_TEST_SIMULATOR_ID:?Pass a booted simulator ID}"
src=pip_swift/pip_swift
mkdir -p "$out"
awk 'BEGIN {print "import UIKit\nimport AVFoundation"}
     /^private enum PlaceholderVideoFactory/ {copy=1; sub("private enum", "enum")}
     copy {print}' "$src/ViewController.swift" |
    xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios15.0-simulator" -parse-as-library -whole-module-optimization \
    "$src/ClockOverlay.swift" "$src/ReferenceStyleTimeVideoComposition.swift" tests/player_clock.swift - -o "$out/test"
xcrun simctl spawn "$sim" "$out/test" "$out"
