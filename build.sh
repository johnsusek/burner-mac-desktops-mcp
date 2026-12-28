#!/bin/bash
# Builds BurnerAgent.app into ~/.local/libexec/burner and links its client at ~/.local/bin/burner.
# Usage: ./build.sh
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALLED="$HOME/.local/libexec/burner/BurnerAgent.app"
STAGED="$HOME/.local/libexec/burner/new/BurnerAgent.app"

"$DIR/scripts/bundle.sh" "$STAGED"
rm -rf "$INSTALLED"
mv "$STAGED" "$INSTALLED"
rmdir "$(dirname "$STAGED")"
mkdir -p "$HOME/.local/bin"
ln -sf "$INSTALLED/Contents/Helpers/burner" "$HOME/.local/bin/burner"
echo "installed $("$HOME/.local/bin/burner" version) at $INSTALLED"
