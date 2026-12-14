#!/bin/bash
# The root half of `stagehand create`, `setup` and `delete`, which run it through sudo in the caller's terminal.
# The installed agent answers only the account that ran sudo, and a new account's password comes from that
# account's keychain (service stagehand-vnc), so it never appears in a command line.
# Usage: sudo /Users/Shared/stagehand/account.sh create|setup|delete USER < input-settings.plist
set -euo pipefail
SHARED=/Users/Shared/stagehand
LABEL=net.johnsolo.stagehand.agent
ACTION=${1:-}
NAME=${2:-}
OWNER=${SUDO_UID:-}
[ "$(id -u)" = 0 ] && [ -n "$OWNER" ] || { echo "run this through sudo"; exit 1; }
[[ "$NAME" =~ ^[a-z_][a-z0-9_]{0,30}$ ]] || { echo "usage: account.sh create|setup|delete USER (a short account name)"; exit 1; }
[ "$NAME" != "$(id -un "$OWNER")" ] || { echo "$NAME is the account running stagehand"; exit 1; }

# A new admin account that can log in over Screen Sharing and skips Setup Assistant on its first login.
create() {
  ! id "$NAME" >/dev/null 2>&1 || { echo "$NAME already exists"; exit 1; }
  local password version build prefs key
  password=$(sudo -u "#$OWNER" /usr/bin/security find-generic-password -s stagehand-vnc -a "$NAME" -w)
  sysadminctl -addUser "$NAME" -fullName "$NAME" -admin
  printf 'passwd /Users/%s %s\n' "$NAME" "$password" | dscl . >/dev/null
  createhomedir -c -u "$NAME" >/dev/null
  dseditgroup -o edit -a "$NAME" -t user com.apple.access_screensharing

  # The keys a new account on macOS 27.2.1 holds once someone has clicked through Setup Assistant.
  version=$(sw_vers -productVersion)
  build=$(sw_vers -buildVersion)
  prefs="/Users/$NAME/Library/Preferences/com.apple.SetupAssistant"

  for key in DidSeeAccessibility DidSeeActivationLock DidSeeAppStore DidSeeAppearanceSetup DidSeeApplePaySetup DidSeeCloudSetup DidSeeIntelligence DidSeeLockdownMode DidSeePrivacy DidSeeScreenTime DidSeeSiriSetup DidSeeSyncSetup DidSeeSyncSetup2 DidSeeTermsOfAddress DidSeeTouchIDSetup DidSeeiCloudLoginForStorageServices GPOnboardingHasShown; do
    defaults write "$prefs" "$key" -bool true
  done

  for key in InitialSetupProductVersion LastPreLoginTasksPerformedVersion LastSeenAgeRangeSelectionProductVersion LastSeenCloudProductVersion LastSeenDiagnosticsProductVersion LastSeenGlassTintUpsellProductVersion LastSeenSiriProductVersion LastSeenSyncProductVersion; do
    defaults write "$prefs" "$key" "$version"
  done

  for key in InitialSetupBuildVersion LastPreLoginTasksPerformedBuild LastSeenBuddyBuildVersion; do
    defaults write "$prefs" "$key" "$build"
  done

  for key in InitialAccountOnMac MiniBuddyLaunchReason MiniBuddyLaunchedPostMigration MiniBuddyShouldLaunchToResumeSetup PreviousBuildVersion PreviousSystemVersion; do
    defaults write "$prefs" "$key" -int 0
  done

  defaults write "$prefs" selectedFDEEscrowType DeclinedFDE
  chown "$NAME:staff" "$prefs.plist"
  touch "/Users/$NAME/.skipbuddy"
  chown "$NAME:staff" "/Users/$NAME/.skipbuddy"
  echo "created $NAME"
}

# Installs the agent and the LaunchAgent that starts it at every login, and the account's socket folder, which
# only that account can write, and copies the owner's input settings in. A logged-in account gets the new agent at once.
setup() {
  local uid home plist
  uid=$(id -u "$NAME")
  home=$(dscl . -read "/Users/$NAME" NFSHomeDirectory | awk '{ print $2 }')
  plist="$home/Library/LaunchAgents/$LABEL.plist"
  install -d -o "$NAME" -g staff -m 755 "$SHARED/$NAME"
  install -d -o "$NAME" -g staff "$home/Applications" "$home/Library/LaunchAgents" "$home/Library/Logs"
  launchctl bootout "gui/$uid/$LABEL" 2>/dev/null || true
  rm -rf "$home/Applications/StagehandAgent.app"
  ditto "$SHARED/StagehandAgent.app" "$home/Applications/StagehandAgent.app"
  chown -R "$NAME:staff" "$home/Applications/StagehandAgent.app"

  cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$home/Applications/StagehandAgent.app/Contents/MacOS/StagehandAgent</string>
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
  <string>$home/Library/Logs/stagehand-agent.log</string>
</dict>
</plist>
EOF

  chown "$NAME:staff" "$plist"

  # A stage session that starts its screen saver locks, and nobody is there to unlock it.
  local uuid saver hotkeys
  uuid=$(ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/IOPlatformUUID/ { print $4 }')
  saver="$home/Library/Preferences/ByHost/com.apple.screensaver.$uuid"
  install -d -o "$NAME" -g staff "$home/Library/Preferences/ByHost"
  defaults write "$saver" idleTime -int 0
  chown "$NAME:staff" "$saver.plist"

  # Do Not Disturb has no setting a script can write, only a shortcut (hotkey 175), bound here to ctrl-option-cmd-D,
  # which `stagehand create` presses once.
  hotkeys="$home/Library/Preferences/com.apple.symbolichotkeys"
  defaults write "$hotkeys" AppleSymbolicHotKeys -dict-add 175 '<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>100</integer><integer>2</integer><integer>1835008</integer></array><key>type</key><string>standard</string></dict></dict>'
  chown "$NAME:staff" "$hotkeys.plist"

  # Keyboards, mice and trackpads are shared by every session, and each session writes its account's input settings
  # to them when it starts, so the account gets the owner's settings (on stdin) before it logs in.
  "$SHARED/StagehandAgent.app/Contents/MacOS/StagehandAgent" --write-inputs "$home" "$NAME"

  if launchctl print "gui/$uid" >/dev/null 2>&1; then launchctl bootstrap "gui/$uid" "$plist"; fi
  echo "set up $NAME for uid $OWNER"
}

# Only accounts this script set up, and only while logged out, so no session loses its work.
delete() {
  [ -d "$SHARED/$NAME" ] || { echo "$NAME is not a stage account (no $SHARED/$NAME)"; exit 1; }
  local uid
  uid=$(id -u "$NAME")

  for _ in $(seq 15); do
    launchctl print "gui/$uid" >/dev/null 2>&1 || break
    sleep 1
  done

  ! launchctl print "gui/$uid" >/dev/null 2>&1 || { echo "$NAME is still logged in; run stagehand --user $NAME logout first"; exit 1; }
  dseditgroup -o edit -d "$NAME" -t user com.apple.access_screensharing
  sysadminctl -deleteUser "$NAME"
  rm -rf "${SHARED:?}/$NAME"
  echo "deleted $NAME"
}

case $ACTION in
  create) create; setup ;;
  setup) setup ;;
  delete) delete ;;
  *) echo "usage: account.sh create|setup|delete USER"; exit 1 ;;
esac
