#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMP="$(mktemp -d /tmp/pip-controls-resubmit.XXXXXX)"
trap 'rm -rf "$TEMP"' EXIT
cp "$ROOT/tests/controls_resubmission.swift" "$TEMP/main.swift"
awk '/^    private func maintainPiPControlsHidden\(/ { copy=1; sub("private func", "func") }
     copy { print }
     copy && /^    }/ { exit }' "$ROOT/pip_swift/pip_swift/ViewController.swift" >> "$TEMP/main.swift"
printf '}\nrunTests()\n' >> "$TEMP/main.swift"
xcrun swiftc "$TEMP/main.swift" -o "$TEMP/test"
"$TEMP/test"
python3 - "$ROOT/pip_swift/pip_swift/ViewController.swift" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
preview = source.split("    private func previewPiPHeight(", 1)[1].split("\n    private func", 1)[0]
commit = source.split("    private func commitPiPHeight(", 1)[1].split("\n    private func", 1)[0]
submission = 'maintainPiPControlsHidden(reason: "minimum height committed", resubmitAfterTransition: true)'
assert "resubmitAfterTransition: true" not in preview
assert commit.count(submission) == 1
assert commit.index("updatePiPSourceGeometry()") < commit.index("if isPiPVisuallyHidden, !isStoppingPiP {") < commit.index(submission)
assert 'reason: "post-start state applied", controller: pictureInPictureController, resubmitAfterTransition: true' in source
print("PASS: final minimum-height commit resubmits once after geometry; preview and coexistence behavior unchanged")
PY
