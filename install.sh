#!/bin/bash
# Build Release and install to /Applications (or ~/Applications if no write access).
set -e
cd "$(dirname "$0")"

xcodegen generate
xcodebuild -project MeetingRecorder.xcodeproj -scheme MeetingRecorder \
  -configuration Release -derivedDataPath DerivedData build

SRC="DerivedData/Build/Products/Release/MeetingRecorder.app"
if [ -w /Applications ]; then
  DEST="/Applications/MeetingRecorder.app"
else
  mkdir -p "$HOME/Applications"
  DEST="$HOME/Applications/MeetingRecorder.app"
fi

rm -rf "$DEST"
cp -R "$SRC" "$DEST"
echo "Installed to: $DEST"
