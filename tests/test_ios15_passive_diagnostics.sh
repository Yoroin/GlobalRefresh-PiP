#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMP="$(mktemp -d /tmp/pip-ios15-passive-logs.XXXXXX)"
trap 'rm -rf "$TEMP"' EXIT
SOURCE="$ROOT/pip_swift/pip_swift/ViewController.swift"
rg -Fq 'static func makeNativeController(' "$ROOT/pip_swift/pip_swift/PiPCoexistenceExperiment.swift"
# Retirement is guarded out on iOS 15. Its runtime gates are exercised by test_controls_trace.
for member in 'func retireNativeController' 'var needsFreshNativeController'; do
    rg -F -A1 "private $member" "$SOURCE" | rg -Fq 'guard #available(iOS 16.0, *), usesIOS15NativeContentRefresh'
done
rg -Fq 'if hasPreparedPiPInfrastructure, needsFreshNativeController {' "$SOURCE"
rg -Fq 'let acceptsSubpixelSource = !self.shouldUsePlayerLayerPiPCompatibility && self.clampedPiPHeight <= 1.01' "$SOURCE"
rg -Fq 'if clampedPiPHeight <= 1.01 { legacyRetryHeight = clampedPiPHeight }' "$SOURCE"
rg -Fq 'self.startPiPSmoothly(preservingMinimumHeight: self.shortcutRetryPreservesMinimumHeight)' "$SOURCE"
# Compare the remaining startup, retry and audio code with the original iOS 15 path.
# Reopening may also size the host, but the hidden appearance stays hidden-only.
rg -Fq 'if isHiddenReferenceSession || clockRecovery == .reopening {' "$SOURCE"
awk '
    /^            if isHiddenReferenceSession \|\| clockRecovery == \.reopening \{$/ {
        if (getline <= 0 || $0 != "                contentController.view.frame = CGRect(origin: .zero, size: currentPiPSize)") exit 1
        print "            if isHiddenReferenceSession {"
        print
        if (getline <= 0 || $0 != "            }") exit 1
        if (getline <= 0 || $0 != "            if isHiddenReferenceSession {") exit 1
        next
    }
    /^        if hasPreparedPiPInfrastructure, needsFreshNativeController \{/ { retirement=1; next }
    retirement && /^        }$/ { retirement=0; next }
    retirement { next }
    /^        pipControllerGeneration \+= 1$/ { next }
    /^        AppDebugLogger.logRuntime\("PiP controller created: generation=/ { next }
    /^            self.retireNativeController\(reason: "startup timeout"\)$/ { next }
    /^        retireNativeController\(reason: "legacy retry"\)$/ { next }
    /^        if clampedPiPHeight <= 1\.01 \{ legacyRetryHeight = clampedPiPHeight }$/ { next }
    { sub(/!self.shouldUsePlayerLayerPiPCompatibility && self.clampedPiPHeight <= 1\.01$/, "self.isHiddenReferenceSession \\&\\& self.isPiPVisuallyHidden") }
    { sub(/self.startPiPSmoothly\(preservingMinimumHeight: self.shortcutRetryPreservesMinimumHeight\)$/, "self.startPiPSmoothly()") }
    /^        guard needsLegacyPiPCompatibility, !shouldUsePlayerLayerPiPCompatibility, !didRetryLegacyPiPStart,$/ {
        if (getline <= 0 || $0 !~ /^              !shortcutRetryPreservesMinimumHeight else \{$/) exit 1
        print "        guard needsLegacyPiPCompatibility, !shouldUsePlayerLayerPiPCompatibility, !didRetryLegacyPiPStart else {"
        next
    }
    /^                if usesIOS15NativeContentRefresh {/ { nativeControls=1; next }
    nativeControls && /^                } else {/ { next }
    nativeControls && /pipController = AVPictureInPictureController\(contentSource: contentSource\)/ {
        print "                pipController = AVPictureInPictureController(contentSource: contentSource)"; next
    }
    nativeControls && /^                }/ { nativeControls=0; next }
    nativeControls { next }
    /^    private var shouldLogIOS15PiPStartup/ { skip=1 }
    skip && /^    private func requestPiPStartWhenReady/ { skip=0 }
    skip { next }
    /^        if shouldLogIOS15PiPStartup/ { errorBlock=1; next }
    errorBlock && /^        }/ { errorBlock=0; next }
    errorBlock { next }
    /logIOS15PiPStartupCheckpoint\(/ { next }
    { print }
' "$SOURCE" > "$TEMP/without-logs.swift"
# Only the old, unused clock label was removed; keep comparing the overlay and host.
git -C "$ROOT" show 7e3c921:pip_swift/pip_swift/ViewController.swift |
    sed '/^        clockLabel = UILabel()/,/^        }$/d' > "$TEMP/official.swift"
for method in preparePiPInfrastructureIfNeeded setupPiPSourceView setupPip setupCustomView \
              attachCustomViewToPiPContent requestPiPStartWhenReady piPStartRetryDelay \
              schedulePiPStartTimeout retryPiPStartWithLegacyControlsStyleFallbackIfNeeded \
              retryLegacyPiPStartIfNeeded prepareCustomViewForPiPStart configurePiPAudioSession \
              releaseMediaAudioSessionForPiPOnly keepPlaybackAlive; do
    for source in official without-logs; do
        awk -v name="$method" '
            $0 ~ "^    private func " name "\\(" { copy=1 }
            copy { print }
            copy && /^    }/ { exit }
        ' "$TEMP/$source.swift" > "$TEMP/$source-$method.swift"
        test -s "$TEMP/$source-$method.swift"
    done
    diff -B "$TEMP/official-$method.swift" "$TEMP/without-logs-$method.swift"
done
rg -A5 'private var shouldPrepareBackingPlayerForPlayback: Bool' "$SOURCE" | rg -q 'return requiresPlayerLayerForPiP'
rg -A3 'private func deferBackingVideoStartIfNeeded' "$SOURCE" | rg -q 'guard shouldPrepareBackingPlayerForPlayback'
for event in 'native construction' 'readiness' 'startPictureInPicture requested' 'startup timeout' \
             'willStart callback' 'didStart callback' 'failedToStart callback'; do
    rg -Fq "\"$event\"" "$SOURCE"
done
printf 'PASS: legacy host, audio and startup baseline with guarded controller rebuilds and minimum-height retries\n'
