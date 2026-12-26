# Shared by install.sh and uninstall.sh: where things live, and proof that they are ours.
LABEL="local.mac-stats"
SUPPORT="$HOME/Library/Application Support"
AGENTS="$HOME/Library/LaunchAgents"
DEST="$SUPPORT/Mac Stats"
PLIST="$AGENTS/$LABEL.plist"
MARKER=".installed-by-mac-stats"
SERVICE="gui/$(id -u)/$LABEL"

fail() { echo "$(basename "$0" .sh): $*" >&2; exit 1; }

# A real folder that belongs to this user, not a link to somewhere else.
own_dir() { [[ -d "$1" && ! -L "$1" && -O "$1" ]]; }
own_file() { [[ -f "$1" && ! -L "$1" && -O "$1" ]]; }
present() { [[ -e "$1" || -L "$1" ]]; }

# The login item is ours only if it runs exactly our server.
plist_is_ours() {
  own_file "$PLIST" && /usr/bin/python3 -I - "$PLIST" "$LABEL" "$DEST/server.py" <<'PY' 2>/dev/null
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    p = plistlib.load(f)
sys.exit(not (p.get("Label") == sys.argv[2] and p.get("ProgramArguments") == ["/usr/bin/python3", "-I", sys.argv[3]]))
PY
}

# Ours if it has our marker. Versions before 1.1.1 had none, so those need our login item and server.
dest_is_ours() {
  own_dir "$DEST" || return 1
  if present "$DEST/$MARKER"; then own_file "$DEST/$MARKER"; return; fi
  plist_is_ours && own_file "$DEST/server.py" && head -1 "$DEST/server.py" | grep -q '^"""Mac Stats: '
}

service_loaded() { launchctl print "$SERVICE" >/dev/null 2>&1; }
service_is_ours() { launchctl print "$SERVICE" 2>/dev/null | grep -qxF "	path = $PLIST"; }

# Do not replace or remove service files until launchd confirms the job is gone.
stop_service() {
  local attempt
  service_loaded || return 0
  service_is_ours || return 1
  launchctl bootout "$SERVICE" || return 1
  for attempt in {1..20}; do
    service_loaded || return 0
    sleep 0.5
  done
  ! service_loaded
}

# Refuse to touch anything that is not part of this installation.
check_ownership() {
  local f
  own_dir "$HOME" && own_dir "$HOME/Library" || fail "your home folder is not a normal folder that you own"
  for f in "$SUPPORT" "$AGENTS"; do
    ! present "$f" || own_dir "$f" || fail "$f is not a normal folder that you own"
  done
  if present "$DEST" && ! dest_is_ours; then
    own_dir "$DEST" && [[ -z "$(ls -A "$DEST")" ]] || fail "$DEST already exists and was not made by Mac Stats. Nothing was changed."
  fi
  ! present "$PLIST" || plist_is_ours || fail "$PLIST belongs to something else. Nothing was changed."
  ! service_loaded || service_is_ours || fail "another service is already called $LABEL. Nothing was changed."
  for f in server.py index.html config.json history.db history.db-journal server.log; do
    ! present "$DEST/$f" || own_file "$DEST/$f" || fail "$DEST/$f is not a normal file that you own. Nothing was changed."
  done
}
