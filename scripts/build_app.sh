#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$PROJECT_DIR/dist/Citrus.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
BUILD_BIN="$PROJECT_DIR/.build/Citrus"

cd "$PROJECT_DIR"
mkdir -p "$PROJECT_DIR/.build"

SWIFT_FILES=()
while IFS= read -r file; do
    SWIFT_FILES+=("$file")
done < <(find "$PROJECT_DIR/Sources/Citrus" -name '*.swift' | sort)

echo "Compiling ${#SWIFT_FILES[@]} Swift files with swiftc (macOS 26 Liquid Glass SDK)..."
swiftc -O -swift-version 5 \
    -target arm64-apple-macosx14.0 \
    -sdk "$(xcrun --show-sdk-path)" \
    -module-name Citrus \
    -framework AppKit \
    -framework SwiftUI \
    -framework Combine \
    -framework ImageIO \
    -framework CoreImage \
    -framework UniformTypeIdentifiers \
    -framework PDFKit \
    -framework Vision \
    -framework AVFoundation \
    -framework CoreMedia \
    -framework ServiceManagement \
    -framework UserNotifications \
    "${SWIFT_FILES[@]}" \
    -o "$BUILD_BIN"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BUILD_BIN" "$MACOS_DIR/Citrus"
chmod +x "$MACOS_DIR/Citrus"
cp "$PROJECT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
if [ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]; then
    cp "$PROJECT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi
if [ -d "$PROJECT_DIR/Resources/Icons" ]; then
    cp -R "$PROJECT_DIR/Resources/Icons" "$RESOURCES_DIR/Icons"
fi
if [ -f "$PROJECT_DIR/Resources/Assets.car" ]; then
    cp "$PROJECT_DIR/Resources/Assets.car" "$RESOURCES_DIR/Assets.car"
fi

codesign --force --deep --sign - "$APP_DIR"

echo "Built $APP_DIR"
