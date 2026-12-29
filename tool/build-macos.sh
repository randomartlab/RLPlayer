#!/usr/bin/env bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
source tool/macos-env.sh
if ! command -v pod >/dev/null; then
  python3 tool/setup-macos.py
  source tool/macos-env.sh
fi
flutter pub get
flutter build macos --release --no-pub
APP="$PROJECT_DIR/build/macos/Build/Products/Release/RLPlayer.app"
bash tool/sign-macos.sh "$APP"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
mkdir -p dist
/usr/bin/ditto "$APP" dist/RLPlayer.app
printf '本机 Mac 应用已就绪：%s\n' "$PROJECT_DIR/dist/RLPlayer.app"
printf '版本：%s；启动：open "%s/dist/RLPlayer.app"\n' "$VERSION" "$PROJECT_DIR"
