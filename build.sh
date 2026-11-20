#!/bin/bash
# Builds and signs StagehandAgent.app and the stagehand client, installs the client to ~/.local/bin,
# and publishes the agent and install.sh to /Users/Shared/stagehand for the stage account.
# If the agent is already running there, it is told to update itself.
# Usage: ./build.sh
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SHARED=/Users/Shared/stagehand
IDENTITY="Developer ID Application: John Susek (WX2UGCD2SK)"
cd "$DIR"

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP="$DIR/.build/StagehandAgent.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/StagehandAgent" "$APP/Contents/MacOS/"
cp "$DIR/Agent/Info.plist" "$APP/Contents/"
codesign --force --options runtime --entitlements "$DIR/Agent/Agent.entitlements" --sign "$IDENTITY" "$APP"
codesign --force --options runtime --sign "$IDENTITY" "$BIN/stagehand"

mkdir -p "$HOME/.local/bin"
cp "$BIN/stagehand" "$HOME/.local/bin/stagehand"
echo "installed $HOME/.local/bin/stagehand"

# The shared folder is sticky and world-writable so the stage account can make the socket and shots in it;
# the agent itself only answers this account's uid.
mkdir -p "$SHARED/drop"
chmod 1777 "$SHARED"
rm -rf "$SHARED/StagehandAgent.app"
ditto "$APP" "$SHARED/StagehandAgent.app"
cp "$DIR/install.sh" "$DIR/allow.sh" "$BIN/stagehand" "$SHARED/"
chmod 755 "$SHARED/install.sh" "$SHARED/allow.sh" "$SHARED/stagehand"
echo "published $SHARED/StagehandAgent.app, the stagehand client, install.sh and allow.sh"

if [ -S "$SHARED/agent.sock" ] && "$HOME/.local/bin/stagehand" update 2>/dev/null; then
  sleep 2
  "$HOME/.local/bin/stagehand" display >/dev/null && echo "agent updated and back up"
else
  echo "agent not reachable; in the stage account run: $SHARED/install.sh"
fi
