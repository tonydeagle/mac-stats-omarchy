#!/bin/bash
# Stops the Mac Stats server and removes everything install.sh created.
set -euo pipefail

DEST="$HOME/Library/Application Support/Mac Stats"
LABEL="local.mac-stats"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
for f in server.py index.html config.json history.db history.db-journal server.log; do
  rm -f "$DEST/$f"
done
rmdir "$DEST" 2>/dev/null || true
echo "Mac Stats is removed."
