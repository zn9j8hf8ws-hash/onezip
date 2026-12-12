#!/bin/zsh
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "$0")/.." && pwd)
PROJECT_DIR="$ROOT_DIR/Extensions"

cd "$PROJECT_DIR"
xcodegen generate --spec project.yml

for scheme in OneZipFinderSync OneZipQuickLook OneZipQuickLookThumbnail; do
    xcodebuild \
        -project OneZipExtensions.xcodeproj \
        -scheme "$scheme" \
        -configuration Release \
        -derivedDataPath "$ROOT_DIR/.build/xcode-extensions-unsigned" \
        -destination "platform=macOS,arch=arm64" \
        CODE_SIGNING_ALLOWED=NO \
        CODE_SIGNING_REQUIRED=NO \
        build >/dev/null
    echo "Extension build passed: $scheme"
done
