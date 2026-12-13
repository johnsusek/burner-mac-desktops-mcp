#!/bin/bash
# Builds and signs StagehandAgent.app and the stagehand client, installs the client to ~/.local/bin,
# and publishes the agent and account.sh to /Users/Shared/stagehand for the stage accounts.
# Agents in logged-in stage accounts are told to update themselves.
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

# Only this account writes the shared folder; account.sh gives each stage account a folder of its own for its socket.
mkdir -p "$SHARED/drop"
chmod 755 "$SHARED" "$SHARED/drop"
rm -rf "$SHARED/StagehandAgent.app"
ditto "$APP" "$SHARED/StagehandAgent.app"
cp "$DIR/account.sh" "$SHARED/account.sh"
chmod 755 "$SHARED/account.sh"
echo "published $SHARED/StagehandAgent.app and account.sh"

"$CLIENT" users | while read -r user state _; do
  [ "$state" = "logged" ] || { echo "$user is logged out; run \`stagehand --user $user update\` after its next login"; continue; }
  "$CLIENT" --user "$user" update >/dev/null
  sleep 2
  "$CLIENT" --user "$user" display >/dev/null || { echo "$user's agent did not come back; see ~/Library/Logs/stagehand-agent.log in that account"; exit 1; }
  echo "updated $user's agent"
done
