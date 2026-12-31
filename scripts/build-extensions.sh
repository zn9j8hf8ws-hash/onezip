#!/bin/zsh
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "$0")/.." && pwd)
PROJECT_DIR="$ROOT_DIR/Extensions"
APP_DIR="$ROOT_DIR/dist/OneZip.app"
PLUGINS_DIR="$APP_DIR/Contents/PlugIns"
INSTALLED_APP="/Applications/OneZip.app"

IDENTITY=${ONEZIP_SIGNING_IDENTITY:-}
TEAM_ID=${ONEZIP_TEAM_ID:-}

if [[ -z "$IDENTITY" ]]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null |
        sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' |
        head -n 1)
fi

if [[ -z "$TEAM_ID" ]]; then
    TEAM_ID=$(plutil -p "$HOME/Library/Preferences/com.apple.dt.Xcode.plist" 2>/dev/null |
        sed -n 's/.*"teamID" => "\([A-Z0-9][A-Z0-9]*\)".*/\1/p' |
        head -n 1)
fi

if [[ -z "$TEAM_ID" && -n "$IDENTITY" ]]; then
    TEAM_ID=$(printf '%s' "$IDENTITY" | sed -n 's/.*(\([A-Z0-9][A-Z0-9]*\))$/\1/p')
fi

if [[ -z "$IDENTITY" || -z "$TEAM_ID" ]]; then
    cat <<'MESSAGE'
没有找到 Apple Development 签名身份。

请在 Xcode > Settings > Accounts 登录 Apple ID，并为 OneZip 选择 Personal Team。
登录后可重新执行：

  scripts/build-extensions.sh

也可以显式提供：

  ONEZIP_SIGNING_IDENTITY='Apple Development: Name (TEAMID)' \
  ONEZIP_TEAM_ID='TEAMID' \
  scripts/build-extensions.sh
MESSAGE
    exit 2
fi

if [[ ! -d "$APP_DIR" ]]; then
    echo "请先运行 scripts/build-app.sh"
    exit 1
fi

cd "$PROJECT_DIR"
xcodegen generate --spec project.yml

for scheme in OneZipFinderSync OneZipQuickLook OneZipQuickLookThumbnail; do
    xcodebuild \
        -project OneZipExtensions.xcodeproj \
        -scheme "$scheme" \
        -configuration Release \
        -derivedDataPath "$ROOT_DIR/.build/xcode-extensions" \
        -destination "platform=macOS,arch=arm64" \
        DEPLOYMENT_POSTPROCESSING=YES \
        STRIP_INSTALLED_PRODUCT=YES \
        CODE_SIGN_STYLE=Automatic \
        DEVELOPMENT_TEAM="$TEAM_ID" \
        -allowProvisioningUpdates \
        build
done

find "$PLUGINS_DIR" -depth -delete 2>/dev/null || true
mkdir -p "$PLUGINS_DIR"
cp -R "$ROOT_DIR/.build/xcode-extensions/Build/Products/Release/OneZipFinderSync.appex" "$PLUGINS_DIR/"
cp -R "$ROOT_DIR/.build/xcode-extensions/Build/Products/Release/OneZipQuickLook.appex" "$PLUGINS_DIR/"
cp -R "$ROOT_DIR/.build/xcode-extensions/Build/Products/Release/OneZipQuickLookThumbnail.appex" "$PLUGINS_DIR/"

for binary in 7zz unar lsar; do
    codesign --force --options runtime --timestamp=none \
        --sign "$IDENTITY" "$APP_DIR/Contents/Resources/$binary"
done
codesign --force --options runtime --timestamp=none \
    --sign "$IDENTITY" "$APP_DIR"

codesign --verify --deep --strict "$APP_DIR"

if [[ "${ONEZIP_SKIP_INSTALL:-0}" == "1" ]]; then
    echo "Extensions signed and embedded with team $TEAM_ID (skipped installing to $INSTALLED_APP)."
    echo "$APP_DIR"
    exit 0
fi

pkill -f "$INSTALLED_APP/Contents/MacOS/OneZip" 2>/dev/null || true
find "$INSTALLED_APP" -depth -delete 2>/dev/null || true
ditto "$APP_DIR" "$INSTALLED_APP"
codesign --verify --deep --strict "$INSTALLED_APP"

pluginkit -a "$INSTALLED_APP/Contents/PlugIns/OneZipFinderSync.appex"
pluginkit -a "$INSTALLED_APP/Contents/PlugIns/OneZipQuickLook.appex"
pluginkit -a "$INSTALLED_APP/Contents/PlugIns/OneZipQuickLookThumbnail.appex"
for extension_id in local.liu.onezip.FinderSync local.liu.onezip.QuickLook local.liu.onezip.Thumbnail; do
    pluginkit -e use -i "$extension_id" || true
done

echo "Extensions signed, embedded, and installed with team $TEAM_ID."
echo "$INSTALLED_APP"
