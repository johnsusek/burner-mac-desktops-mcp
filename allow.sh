#!/bin/bash
# Run in the stage account, in its own Terminal: has the running agent ask to control each named app,
# so the Automation prompt shows while you are here to click Allow. A prompt raised while the account is
# switched out goes unanswered and is saved as a denial, which also turns off a toggle set by hand.
# Usage: /Users/Shared/stagehand/allow.sh "System Events" Notes Finder
set -euo pipefail
[ $# -gt 0 ] || { echo "usage: $0 APP..."; exit 1; }
DIR="$(cd "$(dirname "$0")" && pwd)"

for app in "$@"; do
  if "$DIR/stagehand" run "osascript -e 'tell application \"$app\" to count windows' 2>&1" >/dev/null 2>&1; then
    echo "$app: allowed"
  else
    echo "$app: not allowed"
  fi
done
