#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
"$ROOT_DIR/build.sh" >/dev/null

APP="$ROOT_DIR/build/CPA menubar.app"
ZIP="$ROOT_DIR/build/CPA-menubar-macOS.zip"

rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
echo "$ZIP"
