#!/bin/bash
# Builds and signs BurnerAgent.app and the burner client, installs the client to ~/.local/bin,
# and publishes the agent and account.sh to /Users/Shared/burner for the stage accounts.
# Agents in logged-in stage accounts are told to update themselves.
# Signs with BURNER_IDENTITY, or else the keychain's first Developer ID Application identity.
# Usage: ./build.sh
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
SHARED=/Users/Shared/burner
CLIENT="$HOME/.local/bin/burner"
IDENTITY="${BURNER_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ && !found { print $2; found = 1 }')}"
[ -n "$IDENTITY" ] || { echo "no Developer ID Application identity in the keychain; set BURNER_IDENTITY"; exit 1; }
cd "$DIR"

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP="$DIR/.build/BurnerAgent.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/BurnerAgent" "$APP/Contents/MacOS/"
cp "$DIR/Agent/Info.plist" "$APP/Contents/"
mkdir -p "$APP/Contents/Resources"
xcrun actool "$DIR/Agent/AppIcon.icon" --compile "$APP/Contents/Resources" --app-icon AppIcon --platform macosx --target-device mac --minimum-deployment-target 15.0 --output-partial-info-plist /dev/null >/dev/null
codesign --force --options runtime --sign "$IDENTITY" "$APP"
codesign --force --options runtime --sign "$IDENTITY" "$BIN/burner"

mkdir -p "$HOME/.local/bin"
cp "$BIN/burner" "$CLIENT"
echo "installed $CLIENT"

# Only this account writes the shared folder; account.sh gives each stage account a folder of its own for its socket.
mkdir -p "$SHARED/drop"
chmod 755 "$SHARED" "$SHARED/drop"
rm -rf "$SHARED/BurnerAgent.app"
ditto "$APP" "$SHARED/BurnerAgent.app"
cp "$DIR/account.sh" "$SHARED/account.sh"
chmod 755 "$SHARED/account.sh"
echo "published $SHARED/BurnerAgent.app and account.sh"

"$CLIENT" users | while read -r user state _; do
  [ "$state" = "logged" ] || { echo "$user is logged out; run \`burner --user $user update\` after its next login"; continue; }
  "$CLIENT" --user "$user" update >/dev/null
  sleep 2
  "$CLIENT" --user "$user" display >/dev/null || { echo "$user's agent did not come back; see ~/Library/Logs/burner-agent.log in that account"; exit 1; }
  echo "updated $user's agent"
done
