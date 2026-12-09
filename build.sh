#!/bin/bash
# Builds dist/MacroRunner.app. Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"

APP="dist/MacroRunner.app"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MacroRunner"

# The icon is generated once and reused.
if [ ! -f Resources/AppIcon.icns ]; then
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET"
  if swift Scripts/make_icon.swift "$ICONSET" && iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns; then
    echo "Generated Resources/AppIcon.icns"
  else
    echo "Icon generation failed; building without a custom icon." >&2
  fi
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacroRunner"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

# Ad-hoc signature: enough to run locally and to appear in Privacy & Security.
codesign --force --sign - --identifier local.macrorunner "$APP"

echo "Built $APP"
