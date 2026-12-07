#!/bin/zsh
# Builds "Local AI Manager.app" into build/.
# Usage: scripts/build-app.sh [debug|release]    (default: release)
#        scripts/build-app.sh release --install  (also copies it to /Applications)
set -e
HERE="${0:A:h}"
ROOT="${HERE:h}"
CONFIG="${1:-release}"
BUILD="$HOME/Library/Caches/LocalAIManager-build"
APP="$ROOT/build/Local AI Manager.app"

if [[ -z "$DEVELOPER_DIR" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

swift build --package-path "$ROOT" --scratch-path "$BUILD" -c "$CONFIG"
BIN="$(swift build --package-path "$ROOT" --scratch-path "$BUILD" -c "$CONFIG" --show-bin-path)/LocalAIManager"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LocalAIManager"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null || echo "Note: ad-hoc signing skipped (the app still runs locally)."
echo "Built: $APP"

if [[ "$2" == "--install" ]]; then
  rm -rf "/Applications/Local AI Manager.app"
  cp -R "$APP" "/Applications/"
  echo "Installed: /Applications/Local AI Manager.app"
fi
