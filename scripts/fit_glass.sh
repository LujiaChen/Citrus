#!/usr/bin/env bash
# Fits the radial wheel's glass to a screenshot of a reference wheel over a known test pattern.
#
#   1. bash scripts/fit_glass.sh wallpaper, then set that image as the desktop picture.
#   2. Hide your windows, drag a file until the reference wheel appears, and press ⇧⌘3 while dragging.
#      Do this once in Light Mode and once in Dark Mode.
#   3. bash scripts/fit_glass.sh fit --screenshot shot.png --appearance dark --center x,y
#      (run without arguments for every option)
#   4. Look at the comparison image, then paste the printed values into Sources/Citrus/UI/LensGlassView.swift.
#
# Relative paths are read from the project folder. The test windows are kept off screen.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$PROJECT_DIR/.build/glass-fit"
mkdir -p "$OUT_DIR"

SOURCES=()
while IFS= read -r file; do
    SOURCES+=("$file")
done < <(find "$PROJECT_DIR/Sources/Citrus" -name '*.swift' ! -name main.swift ! -name DebugLog.swift | sort)

swiftc -O -swift-version 5 -j 8 \
    -target arm64-apple-macosx14.0 \
    -sdk "$(xcrun --show-sdk-path)" \
    -module-name GlassFit \
    "${SOURCES[@]}" "$PROJECT_DIR"/Tools/GlassFit/*.swift \
    -o "$OUT_DIR/glass-fit"

cd "$PROJECT_DIR"
# A search takes several minutes, so keep the Mac and its display awake.
exec caffeinate -di "$OUT_DIR/glass-fit" "$@"
