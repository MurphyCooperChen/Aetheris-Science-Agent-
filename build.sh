#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h}"
CONFIG="${1:-release}"
CHANNEL="${2:-dev}"
if [ "$CHANNEL" = "stable" ]; then
  APP_NAME="Aetheris"
  BUNDLE_ID="local.aetheris.desktop"
  DATA_DIR="Aetheris"
  DEFAULT_WORKSPACE="~/Library/Application Support/Aetheris/Workspace"
  RELEASE_PAUSED="false"
else
  CHANNEL="dev"
  APP_NAME="Aetheris Dev"
  BUNDLE_ID="local.aetheris.desktop.dev"
  DATA_DIR="LabCrew"
  DEFAULT_WORKSPACE=""
  RELEASE_PAUSED="false"
fi
APP_DIR="$ROOT/dist/$APP_NAME.app"
SWIFT_FLAGS=(--disable-sandbox)

cd "$ROOT"
swift build "${SWIFT_FLAGS[@]}" -c "$CONFIG"

BIN_DIR="$(swift build "${SWIFT_FLAGS[@]}" -c "$CONFIG" --show-bin-path)"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/ResearchOS" "$APP_DIR/Contents/MacOS/ResearchOS"
cp "$ROOT/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleDisplayName -string "$APP_NAME" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleName -string "$APP_NAME" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -replace AetherisUpdateChannel -string "$CHANNEL" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -replace AetherisDataDirectory -string "$DATA_DIR" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -replace AetherisReleasePaused -bool "$RELEASE_PAUSED" "$APP_DIR/Contents/Info.plist"
/usr/bin/plutil -replace LabCrewUpdateFeedURL -string "https://aetheris-updates.pages.dev/$CHANNEL/manifest.json" "$APP_DIR/Contents/Info.plist"
if [ -n "$DEFAULT_WORKSPACE" ]; then
  /usr/bin/plutil -replace AetherisDefaultWorkspace -string "$DEFAULT_WORKSPACE" "$APP_DIR/Contents/Info.plist"
else
  /usr/bin/plutil -remove AetherisDefaultWorkspace "$APP_DIR/Contents/Info.plist" 2>/dev/null || true
fi
cp "$ROOT/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
rm -rf "$APP_DIR/Contents/Resources/Server"
rm -rf "$APP_DIR/Contents/Resources/ExecutionScripts"
mkdir -p "$APP_DIR/Contents/Resources/ExecutionScripts"
if [ -d "$ROOT/ExecutionScripts" ]; then
  cp -R "$ROOT/ExecutionScripts/." "$APP_DIR/Contents/Resources/ExecutionScripts/"
fi

# Ad-hoc signing keeps the locally built bundle runnable on this Mac.
codesign --force --deep --sign - "$APP_DIR" 2>/dev/null || true

echo "BUILT_APP=$APP_DIR"
echo "UPDATE_CHANNEL=$CHANNEL BUNDLE_ID=$BUNDLE_ID DATA_DIR=$DATA_DIR"
