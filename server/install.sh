#!/bin/bash
# Installs the Mac Stats server for the current user. Run again to update; your settings are kept.
# Usage: ./install.sh [--port 8787]
set -euo pipefail

SRC="$(cd "$(dirname "$0")" && pwd)"
[[ "$(uname)" == "Darwin" ]] || { echo "install: this part runs on the Mac" >&2; exit 1; }
source "$SRC/common.sh"

PORT=""
if [[ "${1:-}" == "--port" ]]; then
  PORT="${2:-}"
  [[ "$PORT" =~ ^[0-9]{4,5}$ ]] && (( PORT >= 1024 && PORT <= 65535 )) || fail "--port needs a number from 1024 to 65535"
elif [[ $# -gt 0 ]]; then
  fail "unknown option: $1"
fi

[[ "$(id -u)" != "0" ]] || fail "run this as your normal user, not as root"
xcode-select -p >/dev/null 2>&1 || fail "Python is missing. Run 'xcode-select --install', then try again."
check_ownership
[[ -z "$PORT" || ! -f "$DEST/config.json" ]] || fail "already installed; change the port in $DEST/config.json"

# Prepare and check everything in a private folder first, then move each file into place in one step.
mkdir -p "$SUPPORT" "$AGENTS"
STAGE="$(mktemp -d "$SUPPORT/.mac-stats.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
cp "$SRC/server.py" "$SRC/index.html" "$STAGE/"
[[ ! -f "$DEST/config.json" ]] || cp "$DEST/config.json" "$STAGE/config.json"
echo "https://github.com/tonydeagle/mac-stats-omarchy" > "$STAGE/$MARKER"

/usr/bin/python3 -I - "$STAGE" "$LABEL" "$DEST" "${PORT:-8787}" <<'PY'
import json, os, plistlib, subprocess, sys
stage, label, dest, port = sys.argv[1:]
path = os.path.join(stage, "config.json")
try:
    with open(path) as f:
        config = json.load(f)
except FileNotFoundError:
    config = {"port": int(port), "disks": [{"name": "Internal", "path": "/System/Volumes/Data"}], "services": []}
except ValueError as e:
    sys.exit(f"install: config.json is not valid JSON: {e}")
if isinstance(config, dict) and "hosts" not in config:
    # This Mac's own Tailscale names, so the page also opens by name.
    config["hosts"] = []
    for cli in ("/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"):
        if os.path.exists(cli):
            try:
                out = subprocess.run([cli, "status", "--json"], capture_output=True, timeout=10).stdout
                name = json.loads(out)["Self"]["DNSName"].rstrip(".").lower()
                config["hosts"] = [name.split(".")[0], name] if name else []
                break
            except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired):
                pass
    with open(path, "w") as f:
        json.dump(config, f, indent=2)
        f.write("\n")
with open(os.path.join(stage, "agent.plist"), "wb") as f:
    plistlib.dump({"Label": label, "ProgramArguments": ["/usr/bin/python3", "-I", dest + "/server.py"],
                   "WorkingDirectory": dest, "RunAtLoad": True, "KeepAlive": True, "ThrottleInterval": 15,
                   "StandardOutPath": dest + "/server.log", "StandardErrorPath": dest + "/server.log"}, f)
PY

ADDRESS="$(/usr/bin/python3 -I "$STAGE/server.py" --address)"
[[ -n "$ADDRESS" ]] || fail "Tailscale is not connected. Connect it, then run this again."
if ! service_loaded; then
  HOSTPORT="${ADDRESS#http://}"
  ! nc -z -G 2 "${HOSTPORT%:*}" "${HOSTPORT##*:}" 2>/dev/null || fail "port ${HOSTPORT##*:} is already used by something else. Try --port 8790."
fi

check_ownership
[[ -d "$DEST" ]] || mkdir "$DEST"
for f in "$MARKER" config.json index.html server.py; do
  mv -f "$STAGE/$f" "$DEST/$f"
done
mv -f "$STAGE/agent.plist" "$PLIST"

if service_loaded; then
  launchctl bootout "$SERVICE" 2>/dev/null || true
  for _ in {1..20}; do service_loaded || break; sleep 0.5; done
fi
launchctl bootstrap "gui/$(id -u)" "$PLIST"

for _ in {1..15}; do
  if curl -fs --noproxy '*' -m 5 "$ADDRESS/api/now" 2>/dev/null | grep -q '"cpu"' &&
     launchctl print "$SERVICE" 2>/dev/null | grep -q 'state = running'; then
    echo "Mac Stats is running: $ADDRESS"
    echo
    echo "On Omarchy, after adding the plugin, run:"
    echo "  omarchy bar set tonydeagle.mac-stats address $ADDRESS"
    echo
    echo "Services, drives and names: $DEST/config.json"
    exit 0
  fi
  sleep 1
done
fail "the server did not start. See $DEST/server.log"
