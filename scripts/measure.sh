#!/bin/bash
# Shows what each running copy of the app costs, including the web processes macOS starts for it.
# Usage: scripts/measure.sh [seconds]
set -euo pipefail
cd "$(dirname "$0")/.."
COPIES="$(pgrep -f 'Port Radar.*\.app/Contents/MacOS/PortRadar$' || true)"
[ -n "$COPIES" ] || { echo "Port Radar is not running."; exit 1; }
for APP in $COPIES; do
  FILE="$(ps -o command= -p "$APP")"
  echo "${FILE%/Contents/MacOS/*}"
  case "$FILE" in "$PWD"/*) ;; *) echo "  Note: this copy was not built from this folder, so it may be an old version." ;; esac
  swift scripts/measure.swift "$APP" "${1:-15}"
done
