#!/bin/bash
# Build Release and install to /Applications (or ~/Applications if no write access).
set -e
cd "$(dirname "$0")"

xcodegen generate
xcodebuild -project OnlineClassTranscriber.xcodeproj -scheme OnlineClassTranscriber \
  -configuration Release -derivedDataPath DerivedData build

SRC="DerivedData/Build/Products/Release/OnlineClassTranscriber.app"
if [ -w /Applications ]; then
  DEST="/Applications/OnlineClassTranscriber.app"
else
  mkdir -p "$HOME/Applications"
  DEST="$HOME/Applications/OnlineClassTranscriber.app"
fi

rm -rf "$DEST"
cp -R "$SRC" "$DEST"
echo "Installed to: $DEST"
