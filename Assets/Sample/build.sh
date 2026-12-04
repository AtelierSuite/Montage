#!/bin/zsh
# Builds the app's frameworks, then writes the Horizons project with build.swift.
# Usage: ./build.sh [en|ja] [package]   (defaults to en, into Horizons.montage)
set -e
SCRIPT_DIR=${0:A:h}
DERIVED_DATA=${DERIVED_DATA:-/tmp/montage-sample-dd}
xcodebuild build -project "$SCRIPT_DIR/../../Montage.xcodeproj" -scheme 'Montage for Mac' -destination 'platform=macOS' \
  -derivedDataPath $DERIVED_DATA -quiet >/dev/null
PRODUCTS=$DERIVED_DATA/Build/Products/Debug
swiftc -O -F $PRODUCTS -framework MontageEngine "$SCRIPT_DIR/build.swift" -o $DERIVED_DATA/build-horizons \
  -Xlinker -rpath -Xlinker $PRODUCTS
$DERIVED_DATA/build-horizons ${1:-en} $2
