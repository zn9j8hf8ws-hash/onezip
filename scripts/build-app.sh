#!/bin/zsh
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR="$ROOT_DIR/.build"
APP_DIR="$ROOT_DIR/dist/OneZip.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

cd "$ROOT_DIR"
if swift build -c release --arch arm64 --product OneZip >/dev/null 2>&1 && [ -f "$BUILD_DIR/arm64-apple-macosx/release/OneZip" ]; then
    APP_BINARY="$BUILD_DIR/arm64-apple-macosx/release/OneZip"
else
    swift build -c release --product OneZip
    APP_BINARY="$BUILD_DIR/release/OneZip"
fi

# 先清掉旧包，避免旧语言目录、旧扩展等历史文件残留进新包。
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
chmod u+w \
    "$MACOS_DIR/OneZip" \
    "$RESOURCES_DIR/7zz" \
    "$RESOURCES_DIR/unar" \
    "$RESOURCES_DIR/lsar" 2>/dev/null || true
cp "$APP_BINARY" "$MACOS_DIR/OneZip"
strip -x "$MACOS_DIR/OneZip" 2>/dev/null || true
cp "$ROOT_DIR/Resources/7zz" "$RESOURCES_DIR/7zz"
cp "$ROOT_DIR/Resources/unar" "$RESOURCES_DIR/unar"
cp "$ROOT_DIR/Resources/lsar" "$RESOURCES_DIR/lsar"
for tool in 7zz unar lsar; do
    archs=$(lipo -archs "$RESOURCES_DIR/$tool" 2>/dev/null || true)
    if [[ "$archs" == *x86_64* && "$archs" == *arm64* ]]; then
        lipo -thin arm64 "$RESOURCES_DIR/$tool" -output "$RESOURCES_DIR/$tool.arm64"
        mv "$RESOURCES_DIR/$tool.arm64" "$RESOURCES_DIR/$tool"
    fi
done
strip -x "$RESOURCES_DIR/unar" 2>/dev/null || true
strip -x "$RESOURCES_DIR/lsar" 2>/dev/null || true
cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
if [ -d "$ROOT_DIR/Resources/FileIcons" ]; then
    cp "$ROOT_DIR"/Resources/FileIcons/*.icns "$RESOURCES_DIR/"
fi
for icon in "$RESOURCES_DIR"/*.icns; do
    python3 - "$icon" <<'PY'
import struct, sys
path = sys.argv[1]
data = open(path, "rb").read()
if data[:4] != b"icns":
    sys.exit(0)
chunks = []
i = 8
while i + 8 <= len(data):
    kind = data[i:i+4]
    length = struct.unpack(">I", data[i+4:i+8])[0]
    if length < 8 or i + length > len(data):
        sys.exit(0)
    chunks.append((kind, data[i:i+length]))
    i += length
ic09 = next((payload for kind, payload in chunks if kind == b"ic09"), None)
ic14 = next((payload for kind, payload in chunks if kind == b"ic14"), None)
if ic09 is None or ic14 is None or ic09[8:] != ic14[8:]:
    sys.exit(0)
out = bytearray(data[:8])
for kind, payload in chunks:
    if kind == b"ic14":
        continue
    out += payload
out[4:8] = struct.pack(">I", len(out))
open(path, "wb").write(out)
PY
done
cp "$ROOT_DIR/Resources/7zip-License.txt" "$RESOURCES_DIR/7zip-License.txt"
cp "$ROOT_DIR/Resources/7zz-COPYING.txt" "$RESOURCES_DIR/7zz-COPYING.txt"
cp "$ROOT_DIR/Resources/7zz-PATCHED-NOTICE.txt" "$RESOURCES_DIR/7zz-PATCHED-NOTICE.txt"
cp "$ROOT_DIR/Resources/XADMaster-License.txt" "$RESOURCES_DIR/XADMaster-License.txt"
cp "$ROOT_DIR/Resources/XADMaster-PATCHED-NOTICE.txt" "$RESOURCES_DIR/XADMaster-PATCHED-NOTICE.txt"
cp "$ROOT_DIR/Resources/libdeflate-COPYING.txt" "$RESOURCES_DIR/libdeflate-COPYING.txt"
if [ -d "$ROOT_DIR/Resources/Localization" ]; then
    mkdir -p "$RESOURCES_DIR/Localization"
    cp "$ROOT_DIR/Resources/Localization/strings.json" "$RESOURCES_DIR/Localization/strings.json"
    for lproj in "$ROOT_DIR"/Resources/Localization/*.lproj; do
        [ -d "$lproj" ] && cp -R "$lproj" "$RESOURCES_DIR/"
    done
fi
cp "$ROOT_DIR/Support/Info.plist" "$CONTENTS_DIR/Info.plist"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"
chmod +x "$MACOS_DIR/OneZip" "$RESOURCES_DIR/7zz" "$RESOURCES_DIR/unar" "$RESOURCES_DIR/lsar"

codesign --force --sign - --timestamp=none "$RESOURCES_DIR/7zz" >/dev/null
codesign --force --sign - --timestamp=none "$RESOURCES_DIR/unar" >/dev/null
codesign --force --sign - --timestamp=none "$RESOURCES_DIR/lsar" >/dev/null
codesign --force --sign - --timestamp=none "$APP_DIR" >/dev/null
"$ROOT_DIR/scripts/build-extensions.sh"
du -sh "$APP_DIR"
