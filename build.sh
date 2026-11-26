#!/bin/bash
# Builds and signs StagehandAgent.app and the stagehand client, installs the client to ~/.local/bin,
# and publishes the agent and install.sh to /Users/Shared/stagehand for the stage account.
# If the agent is already running there, it is told to update itself.
# Signs with STAGEHAND_IDENTITY, or else the keychain's first Developer ID Application identity.
# Usage: ./build.sh
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SHARED=/Users/Shared/stagehand
CLIENT="$HOME/.local/bin/stagehand"
IDENTITY="${STAGEHAND_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ && !found { print $2; found = 1 }')}"
[ -n "$IDENTITY" ] || { echo "no Developer ID Application identity in the keychain; set STAGEHAND_IDENTITY"; exit 1; }
cd "$DIR"

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP="$DIR/.build/StagehandAgent.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/StagehandAgent" "$APP/Contents/MacOS/"
cp "$DIR/Agent/Info.plist" "$APP/Contents/"
codesign --force --options runtime --sign "$IDENTITY" "$APP"
codesign --force --options runtime --sign "$IDENTITY" "$BIN/stagehand"

mkdir -p "$HOME/.local/bin"
cp "$BIN/stagehand" "$CLIENT"
echo "installed $CLIENT"

# The shared folder is sticky and world-writable so the stage account can make the socket in it;
# the agent itself only answers this account's uid.
mkdir -p "$SHARED/drop"
chmod 1777 "$SHARED"
rm -rf "$SHARED/StagehandAgent.app"
ditto "$APP" "$SHARED/StagehandAgent.app"
cp "$DIR/install.sh" "$SHARED/install.sh"
chmod 755 "$SHARED/install.sh"
echo "published $SHARED/StagehandAgent.app and install.sh"

"$CLIENT" update || exit 0
sleep 2
"$CLIENT" display >/dev/null || { echo "the agent did not come back; see ~/Library/Logs/stagehand-agent.log in the stage account"; exit 1; }
echo "agent updated and back up"
