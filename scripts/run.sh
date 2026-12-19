#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$PROJECT_DIR/dist/Citrus.app"

# Quit any running instance cleanly first
if pgrep -x "Citrus" >/dev/null 2>&1; then
    echo "Stopping running Citrus instance..."
    osascript -e 'tell application id "com.lukechen.citrus" to quit' >/dev/null 2>&1 || true
    for _ in {1..15}; do
        if ! pgrep -x "Citrus" >/dev/null 2>&1; then
            break
        fi
        sleep 0.1
    done
    if pgrep -x "Citrus" >/dev/null 2>&1; then
        pkill -x "Citrus" >/dev/null 2>&1 || true
        sleep 0.2
    fi
fi

# Rebuild
bash "$PROJECT_DIR/scripts/build_app.sh"

# Relaunch
echo "Launching $APP_DIR..."
open "$APP_DIR"
