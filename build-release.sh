#!/bin/bash
# Universal (arm64 + x86_64) Velto.app zipped for a GitHub release.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${1:-$(tr -d '[:space:]' < VERSION)}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Version must have the form MAJOR.MINOR.PATCH" >&2
  exit 1
fi

# Build each architecture separately so the script also works with Command Line Tools.
# Separate scratch paths: newer SwiftPM versions share one output folder across triples.
for ARCH in arm64 x86_64; do
  for PRODUCT in VeltoApp velto; do
    swift build -c release --triple "$ARCH-apple-macosx13.0" --product "$PRODUCT" --scratch-path ".build/release-$ARCH"
  done
done
ARM_DIR="$(swift build -c release --triple arm64-apple-macosx13.0 --scratch-path .build/release-arm64 --show-bin-path)"
INTEL_DIR="$(swift build -c release --triple x86_64-apple-macosx13.0 --scratch-path .build/release-x86_64 --show-bin-path)"

# Merge both architectures, then assemble the bundle under .build/. make-bundle.sh installs nothing and
# leaves any running Velto alone.
UNIVERSAL=".build/release-universal"
mkdir -p "$UNIVERSAL"
lipo -create "$ARM_DIR/VeltoApp" "$INTEL_DIR/VeltoApp" -output "$UNIVERSAL/VeltoApp"
lipo -create "$ARM_DIR/velto" "$INTEL_DIR/velto" -output "$UNIVERSAL/velto"
VELTO_VERSION="$VERSION" bash make-bundle.sh "$UNIVERSAL" "$UNIVERSAL/VeltoApp" "$UNIVERSAL/velto"
APP="$PWD/$UNIVERSAL/Velto.app"
# Local ad-hoc signature only: this is NOT a Developer ID signature or notarization.
codesign --verify --strict --verbose=2 "$APP"
for ARCH in arm64 x86_64; do
  lipo "$APP/Contents/MacOS/Velto" -verify_arch "$ARCH"
  lipo "$APP/Contents/Helpers/velto" -verify_arch "$ARCH"
done
mkdir -p dist
ARCHIVE="$PWD/dist/Velto-$VERSION-universal.zip"
rm -f "$ARCHIVE"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVE"
echo "Created $ARCHIVE (ad-hoc signed, not notarized)"
