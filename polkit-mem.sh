#!/bin/bash
# Memory of the polkit agent (lxpolkit) in the Gooseberry session, as
# started by the session and with GDK_GL=disable, in one fresh VM
# (run.sh --desktop with MANUAL=1).
#
#   ./polkit-mem.sh [OUTDIR]       default $WORK/polkit-mem-<date>
#
# For each variant: PSS, private and shared memory (smaps_rollup), the
# biggest mappings by PSS, and whether libGL, Mesa (dri) or LLVM are
# mapped. The Mesa drivers are installed first, as a normal install with
# recommended packages has them (run.sh installs without them). Both
# variants are restarted from ssh, so neither is registered for the
# session: the dialog itself is checked by run.sh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-/var/tmp/gooseberry-vm}"
OUTDIR="${1:-$WORK/polkit-mem-$(date +%Y%m%d-%H%M%S)}"
ENVF="$WORK/polkit-mem.env"
mkdir -p "$OUTDIR"
log() { echo "[$(date +%T)] $*" | tee -a "$OUTDIR/log.txt"; }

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
SESSION_ENV='p=$(pgrep -u $(id -u) -nx cocon-panel);
  while IFS= read -r -d "" v; do case "$v" in LANG=*|DISPLAY=*|XAUTHORITY=*|DBUS_SESSION_BUS_ADDRESS=*|XDG_*|PATH=*) export "$v";; esac; done < /proc/$p/environ;'
vx() { vssh "$SESSION_ENV $*"; }
qmp() { python3 "$HERE/qmp.py" "$TRY_QMP" "$@"; }
wait_for() { local t=$1; shift; local end=$((SECONDS+t)); until "$@" >/dev/null 2>&1; do
  [ $SECONDS -ge $end ] && return 1; sleep 2; done; }

qmp type "$TRY_PASS\\n"
wait_for 60 vssh "pgrep -u $TRY_USER -x cocon-panel" || { echo "no session"; exit 1; }
sleep 30
vx "pkill -x cocon-welcome; pkill -x cocon-lock-watc; xset s off -dpms" >/dev/null 2>&1

measure() { # $1 = label
  local p; p=$(vssh "pgrep -u $TRY_USER -nx lxpolkit")
  [ -n "$p" ] || { log "$1: lxpolkit not running"; return; }
  sleep 20
  {
    echo "== $1 (pid $p): $(vssh "tr '\0' ' ' < /proc/$p/cmdline"); env GDK_GL: $(vssh "tr '\0' '\n' < /proc/$p/environ | grep ^GDK_GL || echo unset")"
    vssh "grep -E '^(Rss|Pss|Pss_Anon|Pss_File|Private_Clean|Private_Dirty|Shared_Clean|Shared_Dirty):' /proc/$p/smaps_rollup"
    echo "GL/Mesa/LLVM mappings: $(vssh "grep -oE '/[^ ]*(libGL|libEGL|libgbm|dri/|libLLVM|libgallium)[^ ]*' /proc/$p/maps | sort -u | tr '\n' ' '")"
    echo "biggest mappings by PSS (KiB):"
    vssh "awk '/^[0-9a-f]+-/{n=\$6} /^Pss:/{s[n]+=\$2} END{for(k in s) print s[k], (k==\"\"?\"[anon]\":k)}' /proc/$p/smaps | sort -rn | head -12"
  } | tee -a "$OUTDIR/log.txt"
}

vsudo() { vssh "echo $TRY_PASS | sudo -S -p '' sh -c $(printf '%q' "$*")"; }
vsudo "apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -y -q libgl1-mesa-dri libglx-mesa0 libegl-mesa0" >"$OUTDIR/apt.log" 2>&1 \
  || { log "apt-get failed: see $OUTDIR/apt.log"; exit 1; }
vx "pkill -x lxpolkit; sleep 1; (nohup lxpolkit >/dev/null 2>&1 &)"
sleep 3
measure "plain, with Mesa installed"
vx "pkill -x lxpolkit; sleep 1; (GDK_GL=disable nohup lxpolkit >/dev/null 2>&1 &)"
sleep 3
measure "GDK_GL=disable, with Mesa installed"
log "Done: $OUTDIR"
