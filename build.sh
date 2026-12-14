#!/bin/bash
# Installs the burner client and publishes agent builds to /Users/Shared/burner.
# Signs with BURNER_IDENTITY or the keychain's first Developer ID Application identity.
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

mkdir -p "$(dirname "$CLIENT")"
client_stage="$(mktemp -d "$CLIENT.XXXXXX")"
trap 'rm -rf "$client_stage"' EXIT
staged_client="$client_stage/burner"
install -m 755 "$BIN/burner" "$staged_client"
codesign --force --options runtime --sign "$IDENTITY" "$staged_client"
mv -f "$staged_client" "$CLIENT"
echo "installed $CLIENT"

# account.sh is independent of the agent binary.
mkdir -p "$SHARED/drop"
chmod 755 "$SHARED" "$SHARED/drop"
if ! cmp -s "$DIR/account.sh" "$SHARED/account.sh"; then
  install -m 755 "$DIR/account.sh" "$SHARED/account.sh"
  echo "published $SHARED/account.sh"
fi

# SwiftPM's output stays untouched by codesign so a client build cannot change this fingerprint.
agent_hash="$(shasum -a 256 < "$BIN/BurnerAgent")"
plist_hash="$(shasum -a 256 < "$DIR/Agent/Info.plist")"
icon_hash="$(find Agent/AppIcon.icon -type f -exec shasum -a 256 {} + | LC_ALL=C sort | shasum -a 256)"
fingerprint="$(printf '%s\n' "$agent_hash" "$plist_hash" "$icon_hash" "$IDENTITY" | shasum -a 256)"
published="$SHARED/BurnerAgent.app"
stamp="$SHARED/.agent-build"
if [ -f "$published/Contents/MacOS/BurnerAgent" ] && [ -f "$published/Contents/Info.plist" ] && [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$fingerprint" ]; then
  exit 0
fi

APP="$DIR/.build/BurnerAgent.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/BurnerAgent" "$APP/Contents/MacOS/"
cp "$DIR/Agent/Info.plist" "$APP/Contents/"
mkdir -p "$APP/Contents/Resources"
xcrun actool "$DIR/Agent/AppIcon.icon" --compile "$APP/Contents/Resources" --app-icon AppIcon --platform macosx --target-device mac --minimum-deployment-target 15.0 --output-partial-info-plist /dev/null >/dev/null
codesign --force --options runtime --sign "$IDENTITY" "$APP"

rm -f "$stamp"
rm -rf "$published"
ditto "$APP" "$published"
echo "published $published"

accounts="$("$CLIENT" users --status)"
while IFS=$'\t' read -r user session agent; do
  [ -n "$user" ] || continue
  if [ "$agent" != "ready" ]; then
    echo "$user: session $session, agent unavailable; run \`burner --user $user update\` when its agent is ready"
    continue
  fi

  "$CLIENT" --user "$user" update >/dev/null
  sleep 2
  "$CLIENT" --user "$user" display >/dev/null || { echo "$user's agent did not come back; see ~/Library/Logs/burner-agent.log in that account"; exit 1; }
  echo "updated $user's agent"
done <<< "$accounts"

printf '%s\n' "$fingerprint" > "$stamp"
