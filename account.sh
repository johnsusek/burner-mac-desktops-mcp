#!/bin/bash
# The root half of `burner create`, `setup` and `delete`, which run it through sudo in the caller's terminal.
# The installed agent answers only the account that ran sudo, and a new account's password comes from that
# account's keychain (service burner-vnc), so it never appears in a command line.
# Usage: sudo /usr/local/libexec/burner/account.sh prepare | create USER [--admin] | setup USER | delete USER < input-settings.plist
set -euo pipefail
SHARED=/Users/Shared/burner
OWNER_FILES=$SHARED/owner-files
LABEL=net.johnsolo.burner.agent
# Every account `create` makes joins this group, and setup and delete refuse accounts outside it.
GROUP=burnerstage
ACTION=${1:-}
NAME=${2:-}
ADMIN=${3:-}
OWNER=${SUDO_UID:-}
[ "$(id -u)" = 0 ] && [ -n "$OWNER" ] || { echo "run this through sudo"; exit 1; }

if [ "$ACTION" != prepare ]; then
  [[ "$NAME" =~ ^[a-z_][a-z0-9_]{0,30}$ ]] || { echo "usage: account.sh create|setup|delete USER (a short account name)"; exit 1; }
  [ -z "$ADMIN" ] || { [ "$ACTION" = create ] && [ "$ADMIN" = --admin ]; } || { echo "usage: account.sh create USER [--admin]"; exit 1; }
  [ "$NAME" != "$(id -un "$OWNER")" ] || { echo "$NAME is the account running burner"; exit 1; }
  # sudo -u fails in a working directory the stage account can't read.
  cd /
fi

# The shared folder belongs to root, so nobody can plant a link where root later makes an account's folder. Its
# owner-files folder holds what the owner publishes: the agent build and apps on their way into an account.
# Once root owns the shared folder, the owner can no longer swap it, because /Users/Shared is sticky.
prepare() {
  [ -e "$SHARED" ] || mkdir -m 755 "$SHARED"
  chown -h root:wheel "$SHARED"
  chmod -h 755 "$SHARED"
  [ -d "$SHARED" ] && [ ! -L "$SHARED" ] || { echo "$SHARED is not a folder"; exit 1; }
  [ ! -L "$OWNER_FILES" ] || rm -f "$OWNER_FILES"
  [ -d "$OWNER_FILES" ] || mkdir "$OWNER_FILES"
  chown "$OWNER:staff" "$OWNER_FILES"
  chmod 755 "$OWNER_FILES"
}

# Removes an account that `create` made but couldn't finish, so a retry starts clean.
rollback() {
  set +e
  echo "removing the half-made $NAME"
  dseditgroup -o edit -d "$NAME" -t user com.apple.access_screensharing >/dev/null 2>&1
  dseditgroup -o edit -d "$NAME" -t user "$GROUP" >/dev/null 2>&1
  sysadminctl -deleteUser "$NAME"
  rm -rf "${SHARED:?}/$NAME"
}

# A new account, standard unless --admin, that can log in over Screen Sharing and skips Setup Assistant on its first login.
create() {
  ! id "$NAME" >/dev/null 2>&1 || { echo "$NAME already exists"; exit 1; }
  local password version build home prefs key
  password=$(sudo -u "#$OWNER" /usr/bin/security find-generic-password -s burner-vnc -a "$NAME" -w)
  # The password goes in through dscl below, so it never shows in ps; sysadminctl warns that such an account can't unlock FileVault.
  sysadminctl -addUser "$NAME" -fullName "$NAME" ${ADMIN:+-admin} 2>&1 | { grep -v "No clear text password" || true; }
  trap rollback EXIT
  printf 'passwd /Users/%s %s\n' "$NAME" "$password" | dscl . >/dev/null
  createhomedir -c -u "$NAME" >/dev/null
  dseditgroup -o edit -a "$NAME" -t user com.apple.access_screensharing
  dseditgroup -o read "$GROUP" >/dev/null 2>&1 || dseditgroup -o create -r "Burner stage accounts" "$GROUP"
  dseditgroup -o edit -a "$NAME" -t user "$GROUP"

  # The keys a new account on macOS 27.2.1 holds once someone has clicked through Setup Assistant.
  version=$(sw_vers -productVersion)
  build=$(sw_vers -buildVersion)
  home=$(dscl . -read "/Users/$NAME" NFSHomeDirectory | awk '{ print $2 }')
  prefs="$home/Library/Preferences/com.apple.SetupAssistant.plist"
  sudo -u "$NAME" mkdir -p "$home/Library/Preferences"
  sudo -u "$NAME" plutil -create binary1 "$prefs"

  for key in DidSeeAccessibility DidSeeActivationLock DidSeeAppStore DidSeeAppearanceSetup DidSeeApplePaySetup DidSeeCloudSetup DidSeeIntelligence DidSeeLockdownMode DidSeePrivacy DidSeeScreenTime DidSeeSiriSetup DidSeeSyncSetup DidSeeSyncSetup2 DidSeeTermsOfAddress DidSeeTouchIDSetup DidSeeiCloudLoginForStorageServices GPOnboardingHasShown; do
    sudo -u "$NAME" plutil -replace "$key" -bool YES "$prefs"
  done

  for key in InitialSetupProductVersion LastPreLoginTasksPerformedVersion LastSeenAgeRangeSelectionProductVersion LastSeenCloudProductVersion LastSeenDiagnosticsProductVersion LastSeenGlassTintUpsellProductVersion LastSeenSiriProductVersion LastSeenSyncProductVersion; do
    sudo -u "$NAME" plutil -replace "$key" -string "$version" "$prefs"
  done

  for key in InitialSetupBuildVersion LastPreLoginTasksPerformedBuild LastSeenBuddyBuildVersion; do
    sudo -u "$NAME" plutil -replace "$key" -string "$build" "$prefs"
  done

  for key in InitialAccountOnMac MiniBuddyLaunchReason MiniBuddyLaunchedPostMigration MiniBuddyShouldLaunchToResumeSetup PreviousBuildVersion PreviousSystemVersion; do
    sudo -u "$NAME" plutil -replace "$key" -integer 0 "$prefs"
  done

  sudo -u "$NAME" plutil -replace selectedFDEEscrowType -string DeclinedFDE "$prefs"
  sudo -u "$NAME" touch "$home/.skipbuddy"

  # No widgets on the desktop. The Dock can't be emptied here, because it fills itself in on its first launch.
  prefs="$home/Library/Preferences/com.apple.WindowManager.plist"
  sudo -u "$NAME" plutil -create binary1 "$prefs"
  sudo -u "$NAME" plutil -replace StandardHideWidgets -bool YES "$prefs"
  sudo -u "$NAME" plutil -replace StageManagerHideWidgets -bool YES "$prefs"
  echo "created $NAME"
}

# Installs the agent and the LaunchAgent that starts it at every login, and the account's socket folder, which
# only that account can write, and copies the owner's input settings in. A logged-in account gets the new agent at once.
# Everything in the account's home runs as the account, so a link it planted there can't aim a root write elsewhere.
setup() {
  dseditgroup -o checkmember -m "$NAME" "$GROUP" >/dev/null 2>&1 || { echo "$NAME is not a stage account (not in $GROUP)"; exit 1; }
  local uid home plist uuid saver hotkeys
  uid=$(id -u "$NAME")
  home=$(dscl . -read "/Users/$NAME" NFSHomeDirectory | awk '{ print $2 }')
  plist="$home/Library/LaunchAgents/$LABEL.plist"
  [ ! -L "$SHARED/$NAME" ] || rm -f "$SHARED/$NAME"
  install -d -o "$NAME" -g staff -m 755 "$SHARED/$NAME"
  launchctl bootout "gui/$uid/$LABEL" 2>/dev/null || true
  sudo -u "$NAME" mkdir -p "$home/Applications" "$home/Library/LaunchAgents" "$home/Library/Logs" "$home/Library/Preferences/ByHost"
  sudo -u "$NAME" rm -rf "$home/Applications/BurnerAgent.app"
  sudo -u "$NAME" ditto "$OWNER_FILES/BurnerAgent.app" "$home/Applications/BurnerAgent.app"

  sudo -u "$NAME" tee "$plist" >/dev/null <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$home/Applications/BurnerAgent.app/Contents/MacOS/BurnerAgent</string>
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
  <string>$home/Library/Logs/burner-agent.log</string>
</dict>
</plist>
EOF

  # A stage session that starts its screen saver locks, and nobody is there to unlock it.
  uuid=$(ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/IOPlatformUUID/ { print $4 }')
  saver="$home/Library/Preferences/ByHost/com.apple.screensaver.$uuid.plist"
  sudo -u "$NAME" test -e "$saver" || sudo -u "$NAME" plutil -create binary1 "$saver"
  sudo -u "$NAME" plutil -replace idleTime -integer 0 "$saver"

  # Do Not Disturb has no setting a script can write, only a shortcut (hotkey 175), bound here to ctrl-option-cmd-D,
  # which `burner create` presses once.
  hotkeys="$home/Library/Preferences/com.apple.symbolichotkeys.plist"
  sudo -u "$NAME" test -e "$hotkeys" || sudo -u "$NAME" plutil -create binary1 "$hotkeys"
  sudo -u "$NAME" plutil -extract AppleSymbolicHotKeys raw "$hotkeys" >/dev/null 2>&1 || sudo -u "$NAME" plutil -insert AppleSymbolicHotKeys -dictionary "$hotkeys"
  sudo -u "$NAME" plutil -replace AppleSymbolicHotKeys.175 -xml '<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>100</integer><integer>2</integer><integer>1835008</integer></array><key>type</key><string>standard</string></dict></dict>' "$hotkeys"

  # Keyboards, mice and trackpads are shared by every session, and each session writes its account's input settings
  # to them when it starts, so the account gets the owner's settings (on stdin) before it logs in.
  sudo -u "$NAME" "$OWNER_FILES/BurnerAgent.app/Contents/MacOS/BurnerAgent" --write-inputs "$home"

  if launchctl print "gui/$uid" >/dev/null 2>&1; then launchctl bootstrap "gui/$uid" "$plist"; fi
  echo "set up $NAME for uid $OWNER"
}

# Only accounts `create` made, and only while logged out, so no session loses its work.
delete() {
  dseditgroup -o checkmember -m "$NAME" "$GROUP" >/dev/null 2>&1 || { echo "$NAME is not a stage account (not in $GROUP)"; exit 1; }
  local uid
  uid=$(id -u "$NAME")

  for _ in $(seq 15); do
    launchctl print "gui/$uid" >/dev/null 2>&1 || break
    sleep 1
  done

  ! launchctl print "gui/$uid" >/dev/null 2>&1 || { echo "$NAME is still logged in; run burner --user $NAME logout first"; exit 1; }
  dseditgroup -o edit -d "$NAME" -t user com.apple.access_screensharing
  dseditgroup -o edit -d "$NAME" -t user "$GROUP"
  sysadminctl -deleteUser "$NAME"
  rm -rf "${SHARED:?}/$NAME"
}

case $ACTION in
  prepare) prepare ;;
  create) prepare; create; setup; trap - EXIT ;;
  setup) prepare; setup ;;
  delete) prepare; delete ;;
  *) echo "usage: account.sh create|setup|delete USER"; exit 1 ;;
esac
