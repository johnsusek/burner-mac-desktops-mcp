#!/bin/bash
# Builds and signs BurnerAgent.app, with the burner client and account.sh inside it.
# Signs with BURNER_IDENTITY or the keychain's first Developer ID Application identity.
# Usage: scripts/bundle.sh APP [swift build options]
set -euo pipefail
APP=${1:?usage: scripts/bundle.sh APP [swift build options]}
shift
IDENTITY="${BURNER_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ && !found { print $2; found = 1 }')}"
[ -n "$IDENTITY" ] || { echo "no Developer ID Application identity in the keychain; set BURNER_IDENTITY" >&2; exit 1; }
[ "$(basename "$APP")" = BurnerAgent.app ] || { echo "APP must be named BurnerAgent.app" >&2; exit 1; }
mkdir -p "$(dirname "$APP")"
APP="$(cd "$(dirname "$APP")" && pwd)/BurnerAgent.app"
cd "$(dirname "$0")/.."

swift build -c release "$@"
BIN="$(swift build -c release "$@" --show-bin-path)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/BurnerAgent" "$APP/Contents/MacOS/"
cp "$BIN/burner" "$APP/Contents/Helpers/"
cp Agent/Info.plist "$APP/Contents/"
install -m 755 account.sh "$APP/Contents/Resources/"
xcrun actool Agent/AppIcon.icon --compile "$APP/Contents/Resources" --app-icon AppIcon --platform macosx --target-device mac --minimum-deployment-target 15.0 --output-partial-info-plist /dev/null >/dev/null

# Names the agent by its unsigned parts, so a build that changes only the client leaves running agents alone.
build="$({ shasum -a 256 < "$BIN/BurnerAgent"; shasum -a 256 < Agent/Info.plist; find Agent/AppIcon.icon -type f -exec shasum -a 256 {} + | LC_ALL=C sort; echo "$IDENTITY"; } | shasum -a 256 | cut -c1-16)"
plutil -insert BurnerAgentBuild -string "$build" "$APP/Contents/Info.plist"

codesign --force --options runtime --timestamp --identifier net.johnsolo.burner --sign "$IDENTITY" "$APP/Contents/Helpers/burner"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
