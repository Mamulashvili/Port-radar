#!/bin/bash
# Shows what the running app costs, including the web processes macOS starts for it.
# Usage: scripts/measure.sh [seconds]
set -euo pipefail
cd "$(dirname "$0")/.."
APP="$(pgrep -f 'Port Radar.*\.app/Contents/MacOS/PortRadar' | head -1 || true)"
[ -n "$APP" ] || { echo "Port Radar is not running."; exit 1; }
swift scripts/measure.swift "$APP" "${1:-15}"
