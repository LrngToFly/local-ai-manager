#!/bin/zsh
# Builds "Local AI Manager.app".
# Usage: scripts/build-app.sh [debug|release]    (default: release)
#        scripts/build-app.sh release --install  (also copies it to /Applications)
# The built app is kept in ~/Library/Caches, not in the project, so Spotlight
# lists only the installed copy in /Applications.
set -e
HERE="${0:A:h}"
ROOT="${HERE:h}"
CONFIG="${1:-release}"
BUILD="$HOME/Library/Caches/LocalAIManager-build"
APP="$BUILD/app/Local AI Manager.app"

if [[ -z "$DEVELOPER_DIR" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

swift build --package-path "$ROOT" --scratch-path "$BUILD" -c "$CONFIG"
BIN="$(swift build --package-path "$ROOT" --scratch-path "$BUILD" -c "$CONFIG" --show-bin-path)/LocalAIManager"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LocalAIManager"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP" 2>/dev/null || echo "Note: ad-hoc signing skipped (the app still runs locally)."
echo "Built: $APP"

if [[ "$2" == "--install" ]]; then
  rm -rf "/Applications/Local AI Manager.app"
  cp -R "$APP" "/Applications/"
  rm -rf "$APP"   # keep only the installed copy, so Spotlight lists one
  echo "Installed: /Applications/Local AI Manager.app"
fi
