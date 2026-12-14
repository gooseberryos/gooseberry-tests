#!/bin/bash
# Terminal comparison in the Gooseberry session: install size, start time
# and memory of each terminal emulator, measured in one fresh VM
# (run.sh --desktop with MANUAL=1), plus a screenshot of each. Same method
# as fm-bench.sh.
#
#   ./term-bench.sh [OUTDIR]             default $WORK/term-bench-<date>
#   TERMS="xterm sakura" ./term-bench.sh only these (default: all below)
#
# The VM has no GPU: alacritty and kitty draw with OpenGL on llvmpipe, which
# costs more memory there than with a hardware driver.
#
# For each terminal, from the same logged-in session:
#   disk     "additional disk space" apt reports for it alone (with its
#            recommended packages, as `apt install` does), measured
#            before any of them is installed
#   cold     seconds from start to its window, first start after install
#            (xfce4-terminal: already installed, so not a first start)
#   warm     the same, second start
#   own      PSS (MiB) of the processes it started (helpers and daemons
#            such as xfconfd or gnome-terminal-server included)
#   session  growth of the whole session (user processes and Xorg, PSS)
# Every process it started is killed before the next one runs.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-/var/tmp/gooseberry-vm}"
OUTDIR="${1:-$WORK/term-bench-$(date +%Y%m%d-%H%M%S)}"
ENVF="$WORK/term-bench.env"
FMS="${TERMS:-xfce4-terminal xterm stterm rxvt-unicode zutty sakura lxterminal gnome-terminal gnome-console ptyxis qterminal alacritty kitty}"
mkdir -p "$OUTDIR"
log() { echo "[$(date +%T)] $*" | tee -a "$OUTDIR/bench.log"; }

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
wait_for() { local t=$1; shift; local end=$((SECONDS+t)); until "$@" >/dev/null 2>&1; do
  [ $SECONDS -ge $end ] && return 1; sleep 2; done; }

# package and start command of each terminal
pkg() { echo "$1"; }
cmd() {
  case "$1" in
    rxvt-unicode) echo urxvt ;;
    gnome-console) echo kgx ;;
    *) echo "$1" ;;
  esac
}

# PSS in KiB: of the given pids, or (no pids) of the session = all
# processes of the user plus Xorg
PSS_PY='import os,sys,pwd
uid=pwd.getpwnam(sys.argv[1]).pw_uid
want=set(sys.argv[2:])
tot=0
for p in os.listdir("/proc"):
  if not p.isdigit(): continue
  try:
    if want:
      if p not in want: continue
    else:
      st=os.stat("/proc/"+p)
      comm=open("/proc/%s/comm"%p).read().strip()
      if st.st_uid!=uid and comm!="Xorg": continue
    for l in open("/proc/%s/smaps_rollup"%p):
      if l.startswith("Pss:"): tot+=int(l.split()[1])
  except Exception: pass
print(tot)'
vssh "cat > /tmp/pss.py" <<<"$PSS_PY"
pss() { vsudo "python3 /tmp/pss.py $TRY_USER $*"; }
median3() { local a b c; a=$(pss "$@"); sleep 3; b=$(pss "$@"); sleep 3; c=$(pss "$@"); printf '%s\n' "$a" "$b" "$c" | sort -n | sed -n 2p; }
user_pids() { vssh 'ps -u "$(id -un)" -o pid= | tr -d " " | sort -n'; }
# pids in $2 that are not in $1 (lists of pids, one per line)
new_pids() { grep -vxF -f <(echo "$1") <(echo "$2") | grep -v '^$'; }
dbg() { vssh "ps -u \$(id -un) -o pid=,ppid=,comm=" > "$OUTDIR/ps-$1.txt" 2>&1; }

# ---------- log in ----------
qmp type "$TRY_PASS\\n"
wait_for 60 vssh "pgrep -u $TRY_USER -x cocon-panel" || { echo "no session"; exit 1; }
sleep 20
vx "pkill -x cocon-welcome" >/dev/null 2>&1
# no screen blanking or idle lock while measuring
vx "pkill -x cocon-lock-watc;  # comm is cut to 15 characters
   xset s off -dpms" >/dev/null 2>&1
vssh "xdg-user-dirs-update 2>/dev/null; mkdir -p Documents Music Pictures Videos Downloads; \
  for i in 1 2 3 4 5 6; do cp /usr/share/backgrounds/gooseberry/*.jpg Pictures/photo-\$i.jpg 2>/dev/null; done" >/dev/null 2>&1

# ---------- install sizes, then install all ----------
log "Install sizes"
vsudo "apt-get update -q" >/dev/null 2>&1
printf '%-14s %s\n' terminal disk_MB > "$OUTDIR/disk.txt"
for fm in $FMS; do
  [ "$fm" = none ] && { printf '%-12s %s\n' "$fm" "(installed)" >> "$OUTDIR/disk.txt"; continue; }
  d=$(vsudo "LANG=C apt-get install --assume-no $(pkg "$fm")" 2>/dev/null \
      | sed -n 's/^After this operation, \(.*\) of additional disk space will be used.*/\1/p')
  printf '%-12s %s\n' "$fm" "${d:-?}" >> "$OUTDIR/disk.txt"
done
cat "$OUTDIR/disk.txt" | tee -a "$OUTDIR/bench.log"
log "Installing the terminals (downloads packages)"
pkgs=""; for fm in $FMS; do [ "$fm" = none ] || pkgs="$pkgs $(pkg "$fm")"; done
vsudo "DEBIAN_FRONTEND=noninteractive apt-get install -y -q $pkgs" >"$OUTDIR/apt.log" 2>&1 \
  || { echo "apt-get failed: see $OUTDIR/apt.log"; exit 1; }
vsudo "sync; echo 3 > /proc/sys/vm/drop_caches"
sleep 10

# start one terminal, print the seconds until a new window is shown
START='before=$(wmctrl -l | cut -d" " -f1 | sort); t0=$(date +%s.%N)
nohup sh -c "$1" >/dev/null 2>&1 &
for i in $(seq 1 600); do
  now=$(wmctrl -l | cut -d" " -f1 | sort)
  if [ -n "$(comm -13 <(echo "$before") <(echo "$now"))" ]; then
    echo "$(date +%s.%N) $t0" | awk "{printf \"%.2f\", \$1-\$2}"; exit 0; fi
  sleep 0.05
done; echo timeout'
vssh "cat > /tmp/start.sh" <<<"$START"
start() { vx "bash /tmp/start.sh $(printf '%q' "$1")"; }
kill_new() { # kill every user process not in the baseline
  local now; now=$(user_pids)
  local p; p=$(new_pids "$BASE" "$now" | tr '\n' ' ')
  [ -n "${p// }" ] && vssh "kill -KILL $p 2>/dev/null"; sleep 3; }

printf '%-14s %6s %6s %8s %10s  %s\n' terminal cold_s warm_s own_MiB session_MiB "processes started" > "$OUTDIR/results.txt"
for fm in $FMS; do
  log "== $fm"
  BASE=$(user_pids)
  s0=$(median3)
  cold=$(start "$(cmd "$fm")")
  sleep 15
  kill_new
  BASE=$(user_pids)
  s0=$(median3)
  warm=$(start "$(cmd "$fm")")
  sleep 20
  dbg "$fm"
  new=$(new_pids "$BASE" "$(user_pids)")
  log "pids before: $(echo "$BASE" | wc -l), new: $(echo $new)"
  own=$(median3 $new)
  s1=$(median3)
  names=$(for p in $new; do vssh "cat /proc/$p/comm 2>/dev/null"; done | sort | uniq -c | awk '{printf "%s%s ", $2, ($1>1?"x"$1:"")}')
  qmp screendump "$OUTDIR/$fm.png" >/dev/null
  printf '%-14s %6s %6s %8.1f %10.1f  %s\n' "$fm" "$cold" "$warm" "$(echo "$own/1024" | bc -l)" \
    "$(echo "($s1-$s0)/1024" | bc -l)" "$names" | tee -a "$OUTDIR/results.txt"
  kill_new
done
log "Done: $OUTDIR"
cat "$OUTDIR/disk.txt" "$OUTDIR/results.txt"
