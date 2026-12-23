#!/bin/sh
# Standalone AppKit regression probe; does not use SwiftPM or touch .build.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
python3 -I - "$ROOT" <<'PY'
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
with tempfile.TemporaryDirectory(prefix="matepet-interaction-") as scratch:
    scratch = Path(scratch)
    # Compile the actual host declarations without the unrelated app/MarkdownUI
    # dependencies below them. No hand-copied implementation under test.
    pet_view = (root / "Sources/Moppet/App/PetView.swift").read_text()
    start = pet_view.index('/// Invisible marker view:')
    end = pet_view.index('/// Click/double-click/drag/cursor/right-click layer', start)
    host = scratch / "PetPanelHostingView.swift"
    host.write_text('import AppKit\nimport SwiftUI\n' + pet_view[start:end])
    sources = [
        root / "Sources/Moppet/Pet/PetState.swift",
        root / "Sources/Moppet/Pet/PetRendering.swift",
        root / "Sources/Moppet/Pet/PetInteractionView.swift",
        host,
        root / "tests/PetInteractionRegression.swift",
    ]
    binary = scratch / "PetInteractionRegression"
    subprocess.run([
        "xcrun", "--sdk", "macosx", "swiftc", "-swift-version", "5",
        "-parse-as-library", "-module-name", "PetInteractionRegression",
        *map(str, sources), "-o", str(binary),
    ], check=True, cwd=scratch)
    subprocess.run([str(binary)], check=True, cwd=scratch)
PY
