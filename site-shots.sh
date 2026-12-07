#!/bin/bash
# Screenshots for the home page: boots a fresh VM with the newest packages
# (run.sh --desktop with MANUAL=1), sets the screen to 1920x1080, stages a
# few scenes and saves them, then shuts the VM down.
#
#   ./site-shots.sh [OUTDIR]     default $WORK/site-shots-<date>
#
# Scenes: light desktop (Files and Terminal) and dark desktop (same
# windows, dark mode). Everything shown is the real session: no editing.
# The greeter keeps the size it started with, so the 1280x800 greeter
# and boot splash screenshots of run.sh are used for those.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-/var/tmp/gooseberry-vm}"
OUTDIR="${1:-$WORK/site-shots-$(date +%Y%m%d-%H%M%S)}"
ENVF="$WORK/site-shots.env"
W=1920 H=1080
mkdir -p "$OUTDIR"
log() { echo "[$(date +%T)] $*"; }

log "Booting the VM (about 10 minutes)"
TRY_ENV="$ENVF" MANUAL=1 "$HERE/run.sh" --desktop >"$OUTDIR/run.out" 2>&1 \
  || { echo "VM setup failed: see $OUTDIR/run.out"; exit 1; }
# shellcheck disable=SC1090
. "$ENVF"
trap 'python3 "$HERE/qmp.py" "$TRY_QMP" quit >/dev/null 2>&1; sleep 2; rm -rf "$TRY_RUN" "$ENVF"' EXIT

vssh() {
  ssh -i "$TRY_KEY" -p "$TRY_SSH_PORT" -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$TRY_USER@127.0.0.1" "$@"
}
vsudo() { vssh "echo $TRY_PASS | sudo -S -p '' sh -c $(printf '%q' "$*")"; }
SESSION_ENV='p=$(pgrep -u $(id -u) -nx cocon-panel);
  while IFS= read -r -d "" v; do case "$v" in LANG=*|DISPLAY=*|XAUTHORITY=*|DBUS_SESSION_BUS_ADDRESS=*|XDG_*|PATH=*) export "$v";; esac; done < /proc/$p/environ;'
vx() { vssh "$SESSION_ENV $*"; }
qmp() { python3 "$HERE/qmp.py" "$TRY_QMP" "$@"; }
shot() { qmp screendump "$OUTDIR/$1.png" && log "saved $1.png"; }
wait_for() { local t=$1; shift; local end=$((SECONDS+t)); until "$@" >/dev/null 2>&1; do
  [ $SECONDS -ge $end ] && return 1; sleep 2; done; }

# a neutral host name in the shell prompt
vsudo "hostnamectl hostname gooseberry; sed -i 's/cocon-test/gooseberry/g' /etc/hosts" >/dev/null 2>&1

# ---------- log in ----------
qmp type "$TRY_PASS\\n"
wait_for 60 vssh "pgrep -u $TRY_USER -x cocon-panel" || { echo "no session"; exit 1; }
sleep 8
vx "xrandr -s ${W}x${H}" >/dev/null 2>&1
vx "pkill -x cocon-welcome" >/dev/null 2>&1
vssh "xdg-user-dirs-update 2>/dev/null; mkdir -p Documents Music Pictures Videos Downloads Projects; \
  printf 'Shopping\n- gooseberries\n- bread\n' > Documents/notes.txt" >/dev/null 2>&1
sleep 4

# Files at home, Terminal beside it
vx "nohup cocon-files \$HOME >/dev/null 2>&1 &"
wait_for 20 vx "xdotool search --onlyvisible --classname cocon-files"
FILES=$(vx "xdotool search --onlyvisible --classname cocon-files | tail -1")
vx "xdotool windowsize $FILES 1180 640 windowmove $FILES 190 110"
vx "nohup x-terminal-emulator >/dev/null 2>&1 &"
sleep 4
TERM_ID=$(vx "xdotool getactivewindow")
vx "xdotool windowsize $TERM_ID 840 330 windowmove $TERM_ID 1000 610"
sleep 1
vx "xdotool type --delay 40 'free -h'; xdotool key Return"
# pointer out of the way: no hover effect or tooltip in the pictures
vx "xdotool mousemove 1918 1078"
sleep 3
shot desktop-light

# ---------- dark mode ----------
vx "cocon-ctrl --theme dark" >/dev/null 2>&1
sleep 8
shot desktop-dark
vx "cocon-ctrl --theme light" >/dev/null 2>&1
sleep 4

log "Done: $OUTDIR"
ls -1 "$OUTDIR"/*.png
