#!/bin/bash
# Builds Velto.app (the menu bar app plus the `velto` CLI inside it) and installs it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
BUILD_PATH="$PWD/.build/local-app"
swift build -c release --scratch-path "$BUILD_PATH"
BIN_DIR="$(swift build -c release --scratch-path "$BUILD_PATH" --show-bin-path)"
bash make-bundle.sh "$BUILD_PATH/bundle" "$BIN_DIR/VeltoApp" "$BIN_DIR/velto"
APP="$BUILD_PATH/bundle/Velto.app"
DESTINATION="${VELTO_APP_DIR:-$HOME/Applications}/Velto.app"
mkdir -p "$(dirname "$DESTINATION")"
# A running copy keeps the old code; quit it before replacing, start the new build after.
WAS_RUNNING=false
if pgrep -xq Velto; then WAS_RUNNING=true; pkill -x Velto; sleep 0.5; fi
rm -rf "$DESTINATION"
ditto "$APP" "$DESTINATION"
codesign --verify --strict "$DESTINATION"
echo "Done: $DESTINATION"
if $WAS_RUNNING; then open "$DESTINATION"; fi
