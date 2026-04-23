#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT_DIR/build/CPA menubar.app"
APP_BINARY="$APP/Contents/MacOS/CPAMenubar"

if [[ ! -x "$APP_BINARY" ]]; then
  "$ROOT_DIR/build.sh" >/dev/null
fi

exec "$APP_BINARY"
