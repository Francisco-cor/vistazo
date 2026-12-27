#!/bin/bash
# Installs build/Vistazo.app in /Applications and opens it. It closes a running Vistazo first:
# macOS denies the saved keys to an app that was replaced while it was open.
set -euo pipefail
cd "$(dirname "$0")/.."
NEW="build/Vistazo.app"
APP="/Applications/Vistazo.app"
[[ -d "$NEW" ]] || { echo "Build it first: scripts/build-app.sh" >&2; exit 1; }
codesign --verify --strict --deep "$NEW"

running() { pgrep -f "^$APP/Contents/MacOS/Vistazo" >/dev/null; }
wait_closed() { for _ in $(seq 1 25); do running || return 0; sleep 0.2; done; return 1; }

if running; then
  echo "Closing Vistazo…"
  pkill -TERM -f "^$APP/Contents/MacOS/Vistazo" || true
  wait_closed || { echo "Vistazo is still open. Quit it from its menu bar icon and run this again." >&2; exit 1; }
fi
rm -rf "$APP"
cp -R "$NEW" "$APP"
open "$APP"
echo "Installed and opened $APP"
