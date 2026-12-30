#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../pip_swift/pip_swift"
source=ViewController.swift
rg -qF 'self.renderInlineClock()' "$source"
rg -qF 'guard let clockOverlayView, shouldRenderClockMode, !isPiPSuspendedAtSide' "$source"
rg -qF 'guard lastClockRenderTick != tick' "$source"
rg -qF 'isContentExtremeModeEnabled ? 1.0 : 0.1' "$source"
if rg -i 'energySaver|极致省电|SelfSignedPolicy\.saver|SelfSignedEnergyChanged' -g '*.swift' .; then exit 1; fi
rg -qF 'clockOverlayView = probe.clockOverlay' "$source"
rg -qF 'clockOverlay.configure(height: contentHeight, hidden: !showsClock)' PiPCoexistenceExperiment.swift
if rg 'clockDisplayLink|fpsProbeDisplayLink|ClockMetrics|NetworkTrafficSample|PiPHiddenReferenceClock|PiPHiddenReferenceMetrics' "$source" PiPCoexistenceExperiment.swift; then exit 1; fi
test "$(rg -c 'guard !isHiddenReferenceSession else \{ return false \}' "$source")" -ge 2
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
awk '/^import UIKit/ { print "import Foundation"; print "import CoreGraphics"; print "import Darwin"; next }
     /^import SwiftUI/ {next}
     /^final class ClockOverlayView/{exit}
     {print}' ClockOverlay.swift > "$temp/logic.swift"
xcrun swiftc "$temp/logic.swift" ../../tests/clock_style.swift -o "$temp/check"
"$temp/check"
echo 'PASS: shared refresh driver, retired energy setting ignored, style restoration and traffic sampling'
