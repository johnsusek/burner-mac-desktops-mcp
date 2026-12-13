#!/bin/bash
# Run once in the stage account, in its own Terminal: installs StagehandAgent to ~/Applications,
# starts it in this GUI session at every login, and stores this account's password in its login keychain
# for the agent's Screen Sharing wake. It answers only the account that owns /Users/Shared/stagehand.
# Later agent updates arrive through `stagehand update`, so this only needs running again if the
# LaunchAgent itself changes.
# Usage: /Users/Shared/stagehand/install.sh
set -euo pipefail
SHARED=/Users/Shared/stagehand
LABEL=net.johnsolo.stagehand.agent
APP="$HOME/Applications/StagehandAgent.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
OWNER=$(stat -f %u "$SHARED")
DOMAIN="gui/$(id -u)"
[ "$OWNER" = "$(id -u)" ] && { echo "run this in the stage account, not the account that owns $SHARED"; exit 1; }

mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
rm -rf "$APP"
ditto "$SHARED/StagehandAgent.app" "$APP"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$APP/Contents/MacOS/StagehandAgent</string>
    <string>--allow-uid</string>
    <string>$OWNER</string>
  </array>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardErrorPath</key>
  <string>$HOME/Library/Logs/stagehand-agent.log</string>
</dict>
</plist>
EOF

echo "Enter this account's login password, for the agent's Screen Sharing wake."
security add-generic-password -U -s stagehand-vnc -a "$USER" -w
launchctl bootstrap "$DOMAIN" "$PLIST"
echo "StagehandAgent running for uid $OWNER."
echo "Approve it in System Settings > Privacy & Security under Accessibility and Screen Recording, then switch back."
