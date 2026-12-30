#!/bin/sh
# Regenerate Resources/RothwireServer.icns from the single source of truth
# ../app-icon.svg. The PNG iconset is built in a temporary directory and removed
# afterwards; only the .icns is kept in the repo. Requires iconutil (Xcode
# Command Line Tools) and cairosvg in a throw-away venv under .build/.
set -eu
cd "$(dirname "$0")/.."

command -v iconutil >/dev/null || {
    echo "error: iconutil not found (install Xcode Command Line Tools)" >&2
    exit 1
}

VENV=".build/icon-venv"
if ! "$VENV/bin/python" -c "import cairosvg" 2>/dev/null; then
    echo "Creating $VENV with cairosvg (needs Homebrew cairo: brew install cairo)..."
    python3 -m venv "$VENV"
    "$VENV/bin/pip" install -q cairosvg
fi

ICONSET="$(mktemp -d)/RothwireServer.iconset"
trap 'rm -rf "$(dirname "$ICONSET")"' EXIT
mkdir -p "$ICONSET"

"$VENV/bin/python" - "$ICONSET" <<'PY'
import sys
import cairosvg

iconset = sys.argv[1]
sizes = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for name, px in sizes:
    cairosvg.svg2png(
        url="app-icon.svg",
        write_to=f"{iconset}/{name}",
        output_width=px,
        output_height=px,
    )
PY

iconutil -c icns -o Resources/RothwireServer.icns "$ICONSET"
file Resources/RothwireServer.icns
echo "Built Resources/RothwireServer.icns from app-icon.svg"
