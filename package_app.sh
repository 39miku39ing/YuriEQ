#!/bin/bash
set -e

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="/Applications/YuriEQ.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "🔨 [1/5] Compiling release binary with SwiftPM (Universal 2: arm64 + x86_64)..."
cd "$PROJECT_DIR"
if swift build -c release --arch arm64 --arch x86_64; then
    BIN_DIR=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)
    RELEASE_BIN="$BIN_DIR/yurieq"
else
    echo "⚠️ Universal build failed, falling back to native-arch build"
    swift build -c release
    RELEASE_BIN="$(swift build -c release --show-bin-path)/yurieq"
fi

if [ ! -f "$RELEASE_BIN" ]; then
    echo "❌ Error: Release binary not found at $RELEASE_BIN"
    exit 1
fi

echo "📦 [2/5] Creating App bundle structure at $APP_DIR..."
# If YuriEQ is currently running, don't crash
pkill -x yurieq 2>/dev/null || true
sleep 0.5

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"

echo "🚚 [3/5] Copying binary and resources..."
cp "$RELEASE_BIN" "$MACOS_DIR/yurieq"
chmod +x "$MACOS_DIR/yurieq"

if [ -f "$PROJECT_DIR/AppIcon.icns" ]; then
    cp "$PROJECT_DIR/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi
if [ -f "$PROJECT_DIR/Resources/ThemeArtwork.jpg" ]; then
    cp "$PROJECT_DIR/Resources/ThemeArtwork.jpg" "$RESOURCES_DIR/ThemeArtwork.jpg"
fi

echo "APPL????" > "$CONTENTS_DIR/PkgInfo"

cp "$PROJECT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"

echo "✍️ [4/5] Ad-hoc code signing bundle with entitlements..."
xattr -cr "$APP_DIR"
codesign --force --sign - --identifier com.antigravity.yurieq --entitlements "$PROJECT_DIR/entitlements.plist" "$APP_DIR"
tccutil reset Microphone com.antigravity.yurieq 2>/dev/null || true

echo "🔍 [5/5] Verifying bundle..."
codesign -dv --verbose=2 "$APP_DIR"

echo "🎉 Done! YuriEQ.app successfully installed to $APP_DIR"
