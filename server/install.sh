#!/bin/bash
# Installs the Mac Stats server for the current user. Run again to update; config.json is kept.
# Usage: ./install.sh [--port 8787]
set -euo pipefail

SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/Library/Application Support/Mac Stats"
LABEL="local.mac-stats"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
PORT=""

fail() { echo "install: $*" >&2; exit 1; }

if [[ "${1:-}" == "--port" ]]; then
  PORT="${2:-}"
  [[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT >= 1024 && PORT <= 65535 )) || fail "--port needs a number from 1024 to 65535"
elif [[ $# -gt 0 ]]; then
  fail "unknown option: $1"
fi

[[ "$(uname)" == "Darwin" ]] || fail "this part runs on the Mac"
[[ "$(id -u)" != "0" ]] || fail "run this without sudo"
xcode-select -p >/dev/null 2>&1 || fail "Python is missing. Run 'xcode-select --install', then try again."

mkdir -p "$DEST" "$HOME/Library/LaunchAgents"
if [[ ! -f "$DEST/config.json" ]]; then
  printf '{\n  "port": %s,\n  "disks": [{ "name": "Internal", "path": "/System/Volumes/Data" }],\n  "services": []\n}\n' "${PORT:-8787}" > "$DEST/config.json"
elif [[ -n "$PORT" ]]; then
  fail "already installed; change the port in $DEST/config.json"
fi
cp "$SRC/server.py" "$SRC/index.html" "$DEST/"

ADDRESS="$(/usr/bin/python3 -I "$DEST/server.py" --address)"
[[ -n "$ADDRESS" ]] || fail "Tailscale is not connected. Connect it, then run this again."

/usr/bin/python3 -I - "$PLIST" "$LABEL" "$DEST" <<'PY'
import plistlib, sys
path, label, dest = sys.argv[1:]
with open(path, "wb") as f:
    plistlib.dump({"Label": label, "ProgramArguments": ["/usr/bin/python3", "-I", dest + "/server.py"],
                   "WorkingDirectory": dest, "RunAtLoad": True, "KeepAlive": True, "ThrottleInterval": 15,
                   "StandardOutPath": dest + "/server.log", "StandardErrorPath": dest + "/server.log"}, f)
PY

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null && sleep 1 || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

for _ in {1..15}; do
  if curl -fs --noproxy '*' -m 3 "$ADDRESS/api/now" 2>/dev/null | grep -q '"cpu"' &&
     launchctl print "gui/$(id -u)/$LABEL" 2>/dev/null | grep -q 'state = running'; then
    echo "Mac Stats is running: $ADDRESS"
    echo
    echo "On Omarchy, after adding the plugin, run:"
    echo "  omarchy bar set tonydeagle.mac-stats address $ADDRESS"
    echo
    echo "Services and drives: $DEST/config.json"
    exit 0
  fi
  sleep 1
done
fail "the server did not start. Is the port already in use? See $DEST/server.log"
