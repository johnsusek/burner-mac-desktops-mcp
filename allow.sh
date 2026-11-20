#!/bin/bash
# Run in the stage account, in its own Terminal: asks for permission for StagehandAgent to control each
# named app (click Allow on each prompt). The agent can't ask while the account is switched out.
# Usage: /Users/Shared/stagehand/allow.sh "System Events" Notes Finder
set -euo pipefail
[ $# -gt 0 ] || { echo "usage: $0 APP..."; exit 1; }
RESULT=$(mktemp)
open -n -W --stderr "$RESULT" "$HOME/Applications/StagehandAgent.app" --args --request-automation "$@"
cat "$RESULT"
rm -f "$RESULT"
