#!/bin/bash
# Usage: scripts/release.sh X.Y.Z [--no-publish]
# Builds a universal, notarized burner at that version, commits and tags it, pushes, publishes a GitHub release with docs/releases/X.Y.Z.md as its notes and updates the johnsusek/tap cask.
# --no-publish stops after the zip and cask, commits nothing and puts Agent/Info.plist back.
# Notary credentials belong to the developer team, not one app, so this shares SafariPilot's keychain profile unless $NOTARY_PROFILE names another.
set -euo pipefail

usage="usage: scripts/release.sh X.Y.Z [--no-publish]"
version=${1:?$usage}
profile=${NOTARY_PROFILE:-SafariPilot}
notes="docs/releases/$version.md"
plist=Agent/Info.plist
out=build/release
app="$out/BurnerAgent.app"
zip="$out/burner-$version.zip"
tap="$out/tap"

fail() { echo "$1" >&2; exit 1; }

cd "$(dirname "$0")/.."
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "version must be X.Y.Z"
[[ $# -eq 1 || ($# -eq 2 && $2 == --no-publish) ]] || fail "$usage"
git diff --quiet HEAD -- "$plist" || fail "commit or stash $plist first"
xcrun notarytool history --keychain-profile "$profile" >/dev/null || fail "no notary credentials: run xcrun notarytool store-credentials $profile"

if [[ $# -eq 1 ]]; then
  [[ $(git branch --show-current) == main ]] || fail "release from main"
  [[ -z $(git status --porcelain) ]] || fail "commit or stash changes and untracked files first"
  git cat-file -e "HEAD:$notes" 2>/dev/null || fail "commit release notes at $notes first"
  gh auth status >/dev/null || fail "log in with gh auth login first"
  git fetch -q --tags origin
  git merge-base --is-ancestor origin/main HEAD || fail "origin/main has commits this branch lacks; pull first"
  ! git rev-parse -q --verify "refs/tags/v$version" >/dev/null || fail "tag v$version already exists"
fi

rm -rf "$out"
mkdir -p "$out"
head=$(git rev-parse HEAD)
# Put the version back unless the release commit took it.
trap 'git checkout -q HEAD -- "$plist"' EXIT
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "$(( $(git rev-list --count HEAD) + 1 ))" "$plist"
scripts/bundle.sh "$app" --arch arm64 --arch x86_64

echo "notarizing $app"
ditto -c -k --keepParent "$app" "$out/notarize.zip"
result=$(xcrun notarytool submit "$out/notarize.zip" --keychain-profile "$profile" --wait --output-format json)
verdict=$(plutil -extract status raw - <<< "$result")

if [[ $verdict != Accepted ]]; then
  xcrun notarytool log "$(plutil -extract id raw - <<< "$result")" --keychain-profile "$profile" >&2
  fail "notarization: $verdict"
fi

xcrun stapler staple -q "$app"
spctl --assess --type execute "$app"
ditto -c -k --keepParent "$app" "$zip"
sha=$(shasum -a 256 "$zip" | cut -d' ' -f1)
echo "$sha  $(basename "$zip")" > "$zip.sha256"
sed -e "s/VERSION/$version/" -e "s/SHA256/$sha/" scripts/burner.rb > "$out/burner.rb"

if [[ $# -eq 2 ]]; then
  echo "built $zip (not published)"
  exit 0
fi

# Ready the tap first, so only its push is left once the release is public.
git clone -q https://github.com/johnsusek/homebrew-tap.git "$tap"
cp "$out/burner.rb" "$tap/Casks/burner.rb"
git -C "$tap" add Casks/burner.rb
git -C "$tap" commit -q -m "burner $version"

# Another session may have changed the checkout during the build.
[[ $(git rev-parse HEAD) == "$head" && $(git status --porcelain) == " M $plist" ]] || fail "the checkout changed during the build; run it again"
git commit -q -m "Release $version" -- "$plist"
git tag -a "v$version" -m "burner $version"

if ! git push -q --atomic origin main "v$version"; then
  git tag -d "v$version" >/dev/null
  git reset -q --soft "$head"
  fail "push failed; undid the release commit and tag"
fi

trap 'echo "v$version is pushed but not fully published; run the rest of scripts/release.sh from the failed command by hand" >&2' ERR

# The release stays a draft until every asset is up, so the cask never points at a missing zip.
gh release create "v$version" "$zip" "$zip.sha256" --draft --verify-tag --title "burner $version" --notes-file "$notes"
gh release edit "v$version" --draft=false --latest

git -C "$tap" push -q
echo "released burner $version"
