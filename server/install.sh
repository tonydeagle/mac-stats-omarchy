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
# Backups live in the private staging directory and are retained if recovery fails.
WAS_LOADED=0
HAD_DEST=0
MUTATED=0
TRANSACTION=0
rollback_install() {
  local f
  if (( MUTATED )); then
    # Never replace the files underneath a job that could not be stopped.
    stop_service || return 1
    own_dir "$DEST" && own_dir "$AGENTS" || return 1
    for f in "$MARKER" config.json index.html server.py; do
      ! present "$DEST/$f" || own_file "$DEST/$f" || return 1
      if [[ -f "$STAGE/previous/$f" ]]; then
        cp -p "$STAGE/previous/$f" "$STAGE/restore" &&
          mv -f "$STAGE/restore" "$DEST/$f" || return 1
      else
        rm -f "$DEST/$f" || return 1
      fi
    done
    ! present "$PLIST" || own_file "$PLIST" || return 1
    if [[ -f "$STAGE/previous/agent.plist" ]]; then
      cp -p "$STAGE/previous/agent.plist" "$STAGE/restore" &&
        mv -f "$STAGE/restore" "$PLIST" || return 1
    else
      rm -f "$PLIST" || return 1
    fi
    # Leave pre-existing folders, logs and history untouched.
    if (( ! HAD_DEST )); then rmdir "$DEST" 2>/dev/null || true; fi
  fi
  if (( WAS_LOADED )) && ! service_loaded; then
    launchctl bootstrap "gui/$(id -u)" "$PLIST" || return 1
    service_loaded || return 1
  elif (( WAS_LOADED )); then
    service_is_ours || return 1
  fi
}
finish_install() {
  local status=$?
  trap - EXIT
  if (( status != 0 && TRANSACTION )); then
    if ! rollback_install; then
      echo "install: automatic recovery failed; previous files retained at $STAGE/previous" >&2
      exit "$status"
    fi
    echo "install: restored the previous installation state." >&2
  fi
  rm -rf "$STAGE"
  exit "$status"
}
trap finish_install EXIT
# Let the EXIT handler restore state on interruption too.
trap 'exit 130' INT
trap 'exit 143' TERM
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
mkdir "$STAGE/previous"
[[ ! -d "$DEST" ]] || HAD_DEST=1
if service_loaded; then WAS_LOADED=1; fi
for f in "$MARKER" config.json index.html server.py; do
  [[ ! -f "$DEST/$f" ]] || cp -p "$DEST/$f" "$STAGE/previous/$f"
done
[[ ! -f "$PLIST" ]] || cp -p "$PLIST" "$STAGE/previous/agent.plist"

TRANSACTION=1
stop_service || fail "could not stop Mac Stats; no replacement files were installed."
check_ownership

# Mark the transaction before replacing files; even a partial move must roll back.
[[ -d "$DEST" ]] || mkdir "$DEST"
MUTATED=1
for f in "$MARKER" config.json index.html server.py; do
  mv -f "$STAGE/$f" "$DEST/$f"
done
mv -f "$STAGE/agent.plist" "$PLIST"
launchctl bootstrap "gui/$(id -u)" "$PLIST"

for _ in {1..15}; do
  if curl -fs --noproxy '*' -m 5 "$ADDRESS/api/now" 2>/dev/null | grep -q '"cpu"' &&
     launchctl print "$SERVICE" 2>/dev/null | grep -q 'state = running'; then
    TRANSACTION=0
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
