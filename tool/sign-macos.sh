#!/usr/bin/env bash
# Re-seal the app after Flutter's incremental framework embedding.
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$PROJECT_DIR/build/macos/Build/Products/Release/RLPlayer.app}"
codesign --force --sign - --timestamp=none "$APP/Contents/Frameworks/App.framework"
codesign --force --sign - --timestamp=none \
  --entitlements "$PROJECT_DIR/macos/Runner/Release.entitlements" "$APP"
codesign --verify --deep --strict "$APP"
