#!/bin/zsh
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR="$ROOT_DIR/.build"
APP_DIR="$ROOT_DIR/dist/OneZip.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

cd "$ROOT_DIR"
swift build -c release --product OneZip

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
find "$CONTENTS_DIR/PlugIns" -depth -delete 2>/dev/null || true
chmod u+w \
    "$MACOS_DIR/OneZip" \
    "$RESOURCES_DIR/7zz" \
    "$RESOURCES_DIR/unar" \
    "$RESOURCES_DIR/lsar" 2>/dev/null || true
cp "$BUILD_DIR/release/OneZip" "$MACOS_DIR/OneZip"
cp "$ROOT_DIR/Resources/7zz" "$RESOURCES_DIR/7zz"
cp "$ROOT_DIR/Resources/unar" "$RESOURCES_DIR/unar"
cp "$ROOT_DIR/Resources/lsar" "$RESOURCES_DIR/lsar"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
cp "$ROOT_DIR/Resources/7zip-License.txt" "$RESOURCES_DIR/7zip-License.txt"
cp "$ROOT_DIR/Resources/XADMaster-License.txt" "$RESOURCES_DIR/XADMaster-License.txt"
cp "$ROOT_DIR/Support/Info.plist" "$CONTENTS_DIR/Info.plist"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"
chmod +x "$MACOS_DIR/OneZip" "$RESOURCES_DIR/7zz" "$RESOURCES_DIR/unar" "$RESOURCES_DIR/lsar"

codesign --force --sign - --timestamp=none "$RESOURCES_DIR/7zz" >/dev/null
codesign --force --sign - --timestamp=none "$RESOURCES_DIR/unar" >/dev/null
codesign --force --sign - --timestamp=none "$RESOURCES_DIR/lsar" >/dev/null
codesign --force --sign - --timestamp=none "$APP_DIR" >/dev/null
du -sh "$APP_DIR"
