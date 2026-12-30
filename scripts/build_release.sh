#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DMG=""
SKIP_TESTS=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --out)
      OUT_DMG="$2"
      shift 2
      ;;
    --skip-tests)
      SKIP_TESTS=1
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      echo "Usage: $0 [--out <dmg-path>] [--skip-tests]" >&2
      exit 1
      ;;
  esac
done

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Info.plist")"
if [ -z "$OUT_DMG" ]; then
  OUT_DMG="$ROOT_DIR/dist/YuriEQ-v${VERSION}-Universal.dmg"
fi

cd "$ROOT_DIR"

if [ "$SKIP_TESTS" -eq 0 ]; then
  echo "==> Running Swift unit tests..."
  swift test
fi

echo "==> Building Universal 2 release binary (arm64 + x86_64)..."
if swift build -c release --arch arm64 --arch x86_64; then
  BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
  RELEASE_BIN="$BIN_DIR/yurieq"
else
  echo "Universal build failed, falling back to native arch..."
  swift build -c release
  RELEASE_BIN="$(swift build -c release --show-bin-path)/yurieq"
fi

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/yurieq-release.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

APP_DIR="$STAGE_DIR/dmg_root/YuriEQ.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$RELEASE_BIN" "$APP_DIR/Contents/MacOS/yurieq"
chmod 0755 "$APP_DIR/Contents/MacOS/yurieq"
cp "$ROOT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"
[ -f "$ROOT_DIR/AppIcon.icns" ] && cp "$ROOT_DIR/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
[ -f "$ROOT_DIR/Resources/ThemeArtwork.jpg" ] && cp "$ROOT_DIR/Resources/ThemeArtwork.jpg" "$APP_DIR/Contents/Resources/ThemeArtwork.jpg"

xattr -cr "$APP_DIR" 2>/dev/null || true
codesign --force --sign - --identifier com.antigravity.yurieq --entitlements "$ROOT_DIR/entitlements.plist" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

ln -s /Applications "$STAGE_DIR/dmg_root/Applications"

mkdir -p "$(dirname "$OUT_DMG")"
rm -f "$OUT_DMG"
echo "==> Packaging compressed DMG at $OUT_DMG..."
hdiutil create -volname "YuriEQ" -srcfolder "$STAGE_DIR/dmg_root" -ov -format UDZO -imagekey zlib-level=9 "$OUT_DMG"
codesign --force --sign - "$OUT_DMG" 2>/dev/null || true

SHA256="$(shasum -a 256 "$OUT_DMG" | awk '{print $1}')"
echo "Built:   $OUT_DMG"
echo "Version: v$VERSION"
echo "Binary:  $(file "$APP_DIR/Contents/MacOS/yurieq")"
echo "SHA-256: $SHA256"
