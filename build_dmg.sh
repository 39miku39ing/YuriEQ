#!/bin/bash
set -e

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PATH="/Applications/YuriEQ.app"
DMG_NAME="YuriEQ-Universal.dmg"
DMG_PATH="$PROJECT_DIR/$DMG_NAME"
VERSION_DMG_PATH="$PROJECT_DIR/YuriEQ-v1.02.dmg"
BG_IMG="/tmp/yurieq_dmg_bg.png"
RW_DMG="/tmp/yurieq_rw.dmg"

if [ ! -d "$APP_PATH" ]; then
    echo "🔨 App not found at $APP_PATH. Building app first..."
    "$PROJECT_DIR/package_app.sh"
fi

echo "🎨 [1/6] Generating high-resolution Retina DMG background (144 DPI + HiDPI TIFF)..."
swift "$PROJECT_DIR/generate_dmg_bg.swift" "$BG_IMG"

echo "📦 [2/6] Creating writable staging disk image (60MB HFS+)..."
rm -f "$RW_DMG" "$DMG_PATH" "$PROJECT_DIR/MacAutoRate-Universal.dmg" "$PROJECT_DIR/YuriEQ-v1.01.dmg"
hdiutil detach "/Volumes/YuriEQ" 2>/dev/null || true

hdiutil create -size 60m -fs HFS+ -volname "YuriEQ" -ov "$RW_DMG"

echo "🚚 [3/6] Mounting temporary image and copying files..."
MOUNT_INFO=$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")
DEV_NAME=$(echo "$MOUNT_INFO" | awk 'NR==1{print $1}')
MOUNT_DIR="/Volumes/YuriEQ"

cp -R "$APP_PATH" "$MOUNT_DIR/YuriEQ.app"
ln -s /Applications "$MOUNT_DIR/Applications"

mkdir -p "$MOUNT_DIR/.background"
tiffutil -cathidpicheck /tmp/yurieq_bg_1x.png "$BG_IMG" -out "$MOUNT_DIR/.background/background.tiff"
cp "$BG_IMG" "$MOUNT_DIR/.background/background.png"

if [ -f "$PROJECT_DIR/AppIcon.icns" ]; then
    cp "$PROJECT_DIR/AppIcon.icns" "$MOUNT_DIR/.VolumeIcon.icns"
    if command -v SetFile >/dev/null 2>&1; then
        SetFile -c icnC "$MOUNT_DIR/.VolumeIcon.icns" 2>/dev/null || true
        SetFile -a C "$MOUNT_DIR" 2>/dev/null || true
    fi
fi

echo "✨ [4/6] Configuring Finder layout and drag-and-drop presentation..."
osascript << 'EOF'
tell application "Finder"
    tell disk "YuriEQ"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        -- Outer window bounds {x, y, x+660, y+468} -> 660x440 inner content area (+28pt title bar)
        set the bounds of container window to {300, 150, 960, 618}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set background picture of viewOptions to POSIX file "/Volumes/YuriEQ/.background/background.tiff"
        -- Icons positioned symmetrically at (165, 190) and (495, 190)
        set position of item "YuriEQ.app" of container window to {165, 190}
        set position of item "Applications" of container window to {495, 190}
        close
        open
        update without registering applications
        delay 1.5
        close
    end tell
end tell
EOF

# Hide .background and .fseventsd explicitly
if command -v SetFile >/dev/null 2>&1; then
    SetFile -a V "$MOUNT_DIR/.background" 2>/dev/null || true
fi

echo "🔒 [5/6] Flushing filesystem and unmounting temporary volume..."
sync
sleep 1
hdiutil detach "$MOUNT_DIR" 2>/dev/null || hdiutil detach "$DEV_NAME" -force 2>/dev/null || true

echo "💽 [6/6] Converting to high-compression read-only DMG (UDZO)..."
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" -ov
rm -f "$RW_DMG" "$BG_IMG" /tmp/yurieq_bg_1x.png /tmp/test_bg.png /tmp/test_bg_144.png /tmp/test_bg_hidpi.tiff

echo "✍️ Signing DMG with ad-hoc signature..."
codesign --force --sign - "$DMG_PATH" 2>/dev/null || true
cp -f "$DMG_PATH" "$VERSION_DMG_PATH"

echo "🎉 DMG successfully created at:"
ls -lh "$DMG_PATH" "$VERSION_DMG_PATH"
