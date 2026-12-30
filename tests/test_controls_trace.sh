#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$ROOT/pip_swift/pip_swift/ViewController.swift"
TRACE="$(awk '/^    private func logPiPControlsTrace\(/ { copy=1 }
              copy { print }
              copy && /^    }/ { exit }' "$SOURCE")"

for expected in 'let sessionID = pipControlsTraceSessionID' 'controlsStyle(of: controller)' \
                'visibilityObserver.proxy.flatMap' 'AppDebugLogger.logRuntime' \
                'outer=' 'cachedProxy=' 'on-screen visibility unknown'; do
    rg -Fq "$expected" <<< "$TRACE"
done
if rg -q 'proxy\(for:|maintainPiPControlsHidden|setControlsStyle|UserDefaults|currentKeepAlivePolicy|asyncAfter|Timer' <<< "$TRACE"; then
    printf 'Controls trace must not create a proxy, change controls or preferences, or schedule work.\n' >&2
    exit 1
fi

for event in 'willStart' 'didStart before maintenance' 'didStart completed' 'post-start state applied' \
             'stashOrLock changed' 'protected data becoming unavailable' 'protected data available' \
             'minimum height committed' 'willStop' 'didStop' 'invalidated' 'failedToStart'; do
    rg -Fq "logPiPControlsTrace(\"$event\")" "$SOURCE"
done

awk '
    /self.logPiPControlsTrace\(isSuspended \? "suspended" : "suspension cleared"\)/ { sample=NR }
    /self.logPiPCompetitionProbe\("suspended changed/ { probe=NR }
    END { exit !(sample && probe && sample < probe) }
' "$SOURCE"
printf 'PASS: control snapshots share a session, sample before suspension maintenance, and only read an existing proxy.\n'

awk '
    /^    func pictureInPictureControllerWillStopPictureInPicture\(/ { closing=1 }
    /^    func pictureInPictureControllerDidStopPictureInPicture\(/ { closing=0; stopped=1 }
    closing && /clearMaintainedControls\(|\.restore\(/ { early=1 }
    stopped && /retireNativeController\(reason: "didStop"\)/ { mark=NR }
    stopped && /pipCoexistenceExperiment.restore\(\)/ { restore=NR; stopped=0 }
    END { exit !(!early && mark && restore > mark) }
' "$SOURCE"

GATE="$(sed -n '/^    private var needsFreshNativeController: Bool {/,/^    }/p' "$SOURCE")"
RETIRE="$(sed -n '/^    private func retireNativeController(/,/^    }/p' "$SOURCE" | sed 's/private func/func/')"
xcrun swift -e "
enum AppDebugLogger { static func logRuntime(_ text: String) {} }
let pipControllerGeneration = 1
final class Controller {
    var isPictureInPictureActive = false
    var isPictureInPictureSuspended = false
}
let current = Controller()
var pipController: Controller? = current
weak var retiredNativeController: Controller?
var nativeRetirementReason: String?
var usesIOS15NativeContentRefresh = true
var isHiddenReferenceSession = false
var isPiPTransitioning = false
var isStoppingPiP = false
$RETIRE
$GATE
precondition(!needsFreshNativeController)
for flag in [1,2,5,6] {
    current.isPictureInPictureActive = flag == 1
    current.isPictureInPictureSuspended = flag == 2
    usesIOS15NativeContentRefresh = flag != 5
    isHiddenReferenceSession = flag == 6
    retireNativeController(reason: \"excluded\")
    precondition(retiredNativeController == nil)
}
isHiddenReferenceSession = false
isPiPTransitioning = true
retireNativeController(reason: \"startup timeout\")
retireNativeController(reason: \"startup failure\")
precondition(nativeRetirementReason == \"startup timeout\" && !needsFreshNativeController)
isPiPTransitioning = false
precondition(needsFreshNativeController)
for flag in 1...6 {
    current.isPictureInPictureActive = flag == 1
    current.isPictureInPictureSuspended = flag == 2
    isPiPTransitioning = flag == 3
    isStoppingPiP = flag == 4
    usesIOS15NativeContentRefresh = flag != 5
    isHiddenReferenceSession = flag == 6
    precondition(!needsFreshNativeController)
}
isHiddenReferenceSession = false
pipController = Controller()
precondition(!needsFreshNativeController)
"
printf 'PASS: hide through willStop; only a matching, fully stopped native controller qualifies for replacement.\n'
for reason in 'full data reset' 'startup timeout' 'startup failure' 'shortcut retry' 'invalidated:'; do
    rg -F 'retireNativeController(reason:' "$SOURCE" | rg -Fq "$reason"
done
awk '
    /^    private func startPiPSmoothly\(/ { inside=1 }
    inside && /needsFreshNativeController, !preparePiPInfrastructureIfNeeded/ { check=NR }
    inside && /beginPiPTransition\(/ { start=NR; inside=0 }
    END { exit !(check && start > check) }
' "$SOURCE"
printf 'PASS: startup retries check retirement before opening a new session.\n'
