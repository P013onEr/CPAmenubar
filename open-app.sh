#!/bin/zsh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT_DIR/build/CPA menubar.app"

if [[ ! -d "$APP" ]]; then
  "$ROOT_DIR/build.sh" >/dev/null
fi

open "$APP"
