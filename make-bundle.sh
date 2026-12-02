#!/bin/bash
# Assembles and ad-hoc signs Velto.app from already built binaries. Touches no running process and
# installs nothing; build-app.sh and build-release.sh both call it.
#
# Usage: bash make-bundle.sh <out-dir> <VeltoApp binary> <velto binary>
#   Writes <out-dir>/Velto.app. The version comes from VELTO_VERSION, else from the VERSION file.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
[[ $# -eq 3 ]] || { echo "Usage: bash make-bundle.sh <out-dir> <VeltoApp binary> <velto binary>" >&2; exit 1; }
OUT_DIR="$1" APP_BINARY="$2" CLI_BINARY="$3"
VERSION="${VELTO_VERSION:-$(tr -d '[:space:]' < "$ROOT/VERSION")}"
APP="$OUT_DIR/Velto.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$APP_BINARY" "$APP/Contents/MacOS/Velto"
# SwiftPM records the deployment target (13.0) as the SDK version. macOS then draws the app in its
# old style: no Liquid Glass toolbar, sidebar or controls on macOS 26+. Record the real SDK instead.
vtool -set-build-version macos 13.0 "$(xcrun --show-sdk-version)" -replace -output "$APP/Contents/MacOS/Velto" "$APP/Contents/MacOS/Velto" \
  || { echo "vtool could not record the SDK version in $APP/Contents/MacOS/Velto" >&2; exit 1; }
# Helpers/, not MacOS/: "Velto" and "velto" are the same name on a case-insensitive disk.
cp "$CLI_BINARY" "$APP/Contents/Helpers/velto"
cp "$ROOT/Branding/Velto.icns" "$APP/Contents/Resources/Velto.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>Velto</string>
  <key>CFBundleIdentifier</key><string>co.varell.velto</string>
  <key>CFBundleName</key><string>Velto</string>
  <key>CFBundleDisplayName</key><string>Velto</string>
  <key>CFBundleIconFile</key><string>Velto</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>Velto by Varell</string>
  <key>NSAppTransportSecurity</key><dict>
    <key>NSAllowsArbitraryLoads</key><true/>
  </dict>
</dict></plist>
PLIST
# Sources and probes are user-configured and may use plain http:// on a fully qualified name. Without
# this key App Transport Security blocks them in the bundle only; `swift run` and tests never see it.
if [ "$(plutil -extract NSAppTransportSecurity.NSAllowsArbitraryLoads raw "$APP/Contents/Info.plist")" != "true" ]; then
  echo "Info.plist lacks NSAppTransportSecurity/NSAllowsArbitraryLoads" >&2
  exit 1
fi
# Inside out: the helper first, then the app that seals it.
codesign --force --sign - "$APP/Contents/Helpers/velto"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
