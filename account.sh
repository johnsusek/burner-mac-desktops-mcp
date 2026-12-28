#!/bin/bash
# The root half of `burner create`, `setup` and `delete`, which run it through sudo in the caller's terminal.
# The installed agent answers only the account that ran sudo, and a new account's password comes from that
# account's keychain (service burner-vnc), so it never appears in a command line.
# Usage: sudo /usr/local/libexec/burner/account.sh prepare | create USER [--admin] | setup USER | delete USER < input-settings.plist
set -euo pipefail
# sudo keeps the caller's PATH, whose folders other accounts may be able to write.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
SHARED=/Users/Shared/burner
OWNER_FILES=$SHARED/owner-files
LABEL=net.johnsolo.burner.agent
# Every account `create` makes has this group as its primary group, keeping it out of staff, and setup and delete
# refuse accounts outside it.
GROUP=burneraccounts
ACTION=${1:-}
NAME=${2:-}
ADMIN=${3:-}
OWNER=${SUDO_UID:-}
[ "$(id -u)" = 0 ] && [ -n "$OWNER" ] || { echo "run this through sudo"; exit 1; }

if [ "$ACTION" != prepare ]; then
  [[ "$NAME" =~ ^[a-z_][a-z0-9_]{0,30}$ ]] || { echo "usage: account.sh create|setup|delete USER (a short account name)"; exit 1; }
  [ -z "$ADMIN" ] || { [ "$ACTION" = create ] && [ "$ADMIN" = --admin ]; } || { echo "usage: account.sh create USER [--admin]"; exit 1; }
  [ "$NAME" != "$(id -un "$OWNER")" ] || { echo "$NAME is the account running burner"; exit 1; }
  # sudo -u fails in a working directory the burner account can't read.
  cd /
fi

# The shared folder belongs to root, so nobody can plant a link where root later makes an account's folder. Its
# owner-files folder holds what the owner publishes: the agent build and apps on their way into an account.
# Once root owns the shared folder, the owner can no longer swap it, because /Users/Shared is sticky. A shared
# folder root doesn't own may hold anything another account planted, so it is moved aside rather than adopted, and
# ACLs come off because chown and chmod keep them.
prepare() {
  if [ -L "$SHARED" ] || { [ -e "$SHARED" ] && [ "$(stat -f %u "$SHARED")" != 0 ]; }; then
    mv "$SHARED" "$(mktemp -u "$SHARED.untrusted.XXXXXX")"
  fi

  [ -e "$SHARED" ] || mkdir -m 755 "$SHARED"
  [ -d "$SHARED" ] || { echo "$SHARED is not a folder"; exit 1; }
  chown root:wheel "$SHARED"
  chmod 755 "$SHARED"
  chmod -N "$SHARED"
  if [ -L "$OWNER_FILES" ] || { [ -e "$OWNER_FILES" ] && [ "$(stat -f %u "$OWNER_FILES")" != "$OWNER" ]; }; then rm -rf "$OWNER_FILES"; fi
  [ -d "$OWNER_FILES" ] || mkdir "$OWNER_FILES"
  chown "$OWNER:staff" "$OWNER_FILES"
  chmod 755 "$OWNER_FILES"
  chmod -N "$OWNER_FILES"
}

# Writes the dict entries on stdin as a property list at $1, as the account, so a link it planted there can't
# aim a root write elsewhere.
plist() {
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    echo '<plist version="1.0"><dict>'
    cat
    echo '</dict></plist>'
  } | sudo -u "$NAME" tee "$1" >/dev/null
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
  local password result gid version build home key from to
  password=$(sudo -u "#$OWNER" /usr/bin/security find-generic-password -s burner-vnc -a "$NAME" -w)
  # It goes into a dscl command stream below, so only the letters and digits `burner create` makes get through.
  [[ "$password" =~ ^[A-Za-z0-9]{24}$ ]] || { echo "the burner-vnc keychain item for $NAME is not 24 letters and digits"; exit 1; }
  dseditgroup -o read "$GROUP" >/dev/null 2>&1 || dseditgroup -o create -r "Burner accounts" "$GROUP"
  gid=$(dscl . -read "/Groups/$GROUP" PrimaryGroupID | awk '{ print $2 }')
  # The password goes in through dscl below, so it never shows in ps; sysadminctl warns that such an account can't unlock FileVault.
  sysadminctl -addUser "$NAME" -fullName "$NAME" -GID "$gid" ${ADMIN:+-admin} 2>&1 | { grep -v "No clear text password" || true; }
  trap rollback EXIT
  # dscl exits 0 when a command in its stream fails, so its output is checked instead.
  result=$(printf 'passwd /Users/%s %s\n' "$NAME" "$password" | dscl . 2>&1)
  [[ "$result" != *Error* ]] || { echo "dscl could not set $NAME's password"; exit 1; }
  createhomedir -c -u "$NAME" >/dev/null
  dseditgroup -o edit -a "$NAME" -t user com.apple.access_screensharing
  dseditgroup -o edit -a "$NAME" -t user "$GROUP"

  # The keys a new account on macOS 27.2.1 holds once someone has clicked through Setup Assistant.
  version=$(sw_vers -productVersion)
  build=$(sw_vers -buildVersion)
  home=$(dscl . -read "/Users/$NAME" NFSHomeDirectory | awk '{ print $2 }')
  sudo -u "$NAME" mkdir -p "$home/Library/Preferences"

  {
    for key in DidSeeAccessibility DidSeeActivationLock DidSeeAppStore DidSeeAppearanceSetup DidSeeApplePaySetup DidSeeCloudSetup DidSeeIntelligence DidSeeLockdownMode DidSeePrivacy DidSeeScreenTime DidSeeSiriSetup DidSeeSyncSetup DidSeeSyncSetup2 DidSeeTermsOfAddress DidSeeTouchIDSetup DidSeeiCloudLoginForStorageServices GPOnboardingHasShown; do
      echo "<key>$key</key><true/>"
    done

    for key in InitialSetupProductVersion LastPreLoginTasksPerformedVersion LastSeenAgeRangeSelectionProductVersion LastSeenCloudProductVersion LastSeenDiagnosticsProductVersion LastSeenGlassTintUpsellProductVersion LastSeenSiriProductVersion LastSeenSyncProductVersion; do
      echo "<key>$key</key><string>$version</string>"
    done

    for key in InitialSetupBuildVersion LastPreLoginTasksPerformedBuild LastSeenBuddyBuildVersion; do
      echo "<key>$key</key><string>$build</string>"
    done

    for key in InitialAccountOnMac MiniBuddyLaunchReason MiniBuddyLaunchedPostMigration MiniBuddyShouldLaunchToResumeSetup PreviousBuildVersion PreviousSystemVersion; do
      echo "<key>$key</key><integer>0</integer>"
    done

    echo "<key>selectedFDEEscrowType</key><string>DeclinedFDE</string>"
  } | plist "$home/Library/Preferences/com.apple.SetupAssistant.plist"

  sudo -u "$NAME" touch "$home/.skipbuddy"
  # No widgets on the desktop. The Dock can't be emptied here, because it fills itself in on its first launch.
  echo "<key>StandardHideWidgets</key><true/><key>StageManagerHideWidgets</key><true/>" | plist "$home/Library/Preferences/com.apple.WindowManager.plist"

  # The brightness daemon keeps Night Shift and True Tone per account in root's preferences and puts an account's own
  # on the shared display when it logs in, so a new account starts with a copy of the owner's instead of the defaults.
  from=CBUser-$(dscl . -read "/Users/$(id -un "$OWNER")" GeneratedUID | awk '{ print $2 }')
  to=CBUser-$(dscl . -read "/Users/$NAME" GeneratedUID | awk '{ print $2 }')
  osascript -l JavaScript -e 'function run(keys) { ObjC.import("Foundation"); let store = $.NSUserDefaults.alloc.initWithSuiteName("com.apple.CoreBrightness"); let profile = store.objectForKey(keys[0]); if (profile.isNil()) throw new Error("no " + keys[0]); store.setObjectForKey(profile, keys[1]); store.synchronize }' "$from" "$to" || echo "could not copy your display settings to $NAME, so True Tone and Night Shift may flash at its first login"
  echo "created $NAME"
}

# Installs the agent and the LaunchAgent that starts it at every login, and the account's socket folder, which
# only that account can write, and copies the owner's input settings in. A logged-in account gets the new agent at once.
# Everything in the account's home runs as the account, so a link it planted there can't aim a root write elsewhere.
setup() {
  dseditgroup -o checkmember -m "$NAME" "$GROUP" >/dev/null 2>&1 || { echo "$NAME is not a burner account (not in $GROUP)"; exit 1; }
  local uid home plist uuid saver hotkeys
  uid=$(id -u "$NAME")
  home=$(dscl . -read "/Users/$NAME" NFSHomeDirectory | awk '{ print $2 }')
  plist="$home/Library/LaunchAgents/$LABEL.plist"
  if [ -L "$SHARED/$NAME" ] || { [ -e "$SHARED/$NAME" ] && [ "$(stat -f %u "$SHARED/$NAME")" != "$uid" ]; }; then rm -rf "${SHARED:?}/$NAME"; fi
  install -d -o "$NAME" -g "$GROUP" -m 755 "$SHARED/$NAME"
  chmod -N "$SHARED/$NAME"
  launchctl bootout "gui/$uid/$LABEL" 2>/dev/null || true
  sudo -u "$NAME" mkdir -p "$home/Applications" "$home/Library/LaunchAgents" "$home/Library/Logs" "$home/Library/Preferences/ByHost"
  sudo -u "$NAME" rm -rf "$home/Applications/BurnerAgent.app"
  sudo -u "$NAME" ditto "$OWNER_FILES/BurnerAgent.app" "$home/Applications/BurnerAgent.app"

  plist "$plist" <<EOF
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
EOF

  # A burner session that starts its screen saver locks, and nobody is there to unlock it.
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
  # The commands above start the account's cfprefsd, which would write its older copy of the settings over these
  # files at login, so it goes and the next one reads them.
  launchctl print "gui/$uid" >/dev/null 2>&1 || pkill -U "$uid" -x cfprefsd || true

  if launchctl print "gui/$uid" >/dev/null 2>&1; then launchctl bootstrap "gui/$uid" "$plist"; fi
  echo "set up $NAME for uid $OWNER"
}

# Only accounts `create` made, and only while logged out, so no session loses its work. sysadminctl leaves the
# account's background processes behind, so those go too, with its name in the login window's recent users.
delete() {
  dseditgroup -o checkmember -m "$NAME" "$GROUP" >/dev/null 2>&1 || { echo "$NAME is not a burner account (not in $GROUP)"; exit 1; }
  local uid login count index recent kept=()
  uid=$(id -u "$NAME")
  [ "$uid" -gt 500 ] || { echo "$NAME is a system account"; exit 1; }

  for _ in $(seq 15); do
    launchctl print "gui/$uid" >/dev/null 2>&1 || break
    sleep 1
  done

  ! launchctl print "gui/$uid" >/dev/null 2>&1 || { echo "$NAME is still logged in; run burner logout $NAME first"; exit 1; }
  dseditgroup -o edit -d "$NAME" -t user com.apple.access_screensharing
  dseditgroup -o edit -d "$NAME" -t user "$GROUP"
  sysadminctl -deleteUser "$NAME"
  ! dscl . -read "/Users/$NAME" >/dev/null 2>&1 || { echo "sysadminctl did not delete $NAME"; exit 1; }
  # Nothing can start as the account any more, so once its processes are gone nothing races the removals below.
  launchctl bootout "user/$uid" 2>/dev/null || true
  pkill -KILL -U "$uid" || true
  rm -rf "${SHARED:?}/$NAME"
  login=/Library/Preferences/com.apple.loginwindow
  count=$(plutil -extract RecentUsers raw "$login.plist" 2>/dev/null || echo 0)

  for ((index = 0; index < count; index++)); do
    recent=$(plutil -extract "RecentUsers.$index" raw "$login.plist")
    [ "$recent" = "$NAME" ] || kept+=("$recent")
  done

  [ "${#kept[@]}" = "$count" ] || defaults write "$login" RecentUsers -array ${kept[@]+"${kept[@]}"}
}

case $ACTION in
  prepare) prepare ;;
  create) prepare; create; setup; trap - EXIT ;;
  setup) prepare; setup ;;
  delete) prepare; delete ;;
  *) echo "usage: account.sh create|setup|delete USER"; exit 1 ;;
esac
