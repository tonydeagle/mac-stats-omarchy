#!/bin/bash
# Stops the Mac Stats server and removes what install.sh created, and nothing else.
set -euo pipefail

source "$(cd "$(dirname "$0")" && pwd)/common.sh"

check_ownership
if ! dest_is_ours && ! present "$PLIST" && ! service_loaded; then
  echo "Mac Stats is not installed."
  exit 0
fi

stop_service || fail "could not stop Mac Stats; no files were removed."
check_ownership
if dest_is_ours; then
  rm -f "$PLIST"
  for f in server.py index.html config.json history.db history.db-journal server.log "$MARKER"; do
    rm -f "$DEST/$f"
  done
  rmdir "$DEST" 2>/dev/null || echo "Left your other files in $DEST"
else
  rm -f "$PLIST"
fi
echo "Mac Stats is removed."
