#!/bin/bash
# Usage: scripts/release.sh X.Y.Z
# Bumps the version, commits it, tags vX.Y.Z and pushes; the Release workflow then builds, notarizes and publishes it with docs/releases/X.Y.Z.md as its notes and updates the johnsusek/tap cask.
set -euo pipefail

version=${1:?usage: scripts/release.sh X.Y.Z}
notes="docs/releases/$version.md"
plist=Agent/Info.plist

fail() { echo "$1" >&2; exit 1; }

cd "$(dirname "$0")/.."
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "version must be X.Y.Z"
[[ $(git branch --show-current) == main ]] || fail "release from main"
git diff --quiet HEAD || fail "commit or stash tracked changes first"
! git rev-parse -q --verify "refs/tags/v$version" >/dev/null || fail "tag v$version already exists"
git cat-file -e "HEAD:$notes" 2>/dev/null || fail "commit release notes at $notes first"

plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "$(( $(git rev-list --count HEAD) + 1 ))" "$plist"
git commit -q -m "Release $version" -- "$plist"
git tag -a "v$version" -m "burner $version"
git push -q --atomic origin main "v$version"
echo "pushed v$version; follow it with: gh run watch \$(gh run list -w Release -L 1 --json databaseId -q '.[0].databaseId')"
