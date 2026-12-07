#!/bin/bash
# Try Gooseberry OS by hand in a throwaway KVM virtual machine.
#
#   ./try.sh [start]           boot a fresh VM with Cocon and the Gooseberry
#                              packages, open its window (full screen;
#                              Ctrl+Alt+F toggles) and stop at the
#                              login screen (takes about 10 minutes)
#   ./try.sh swipe N DX DY     touchpad swipe with N fingers (1-4); DX, DY in
#                              touchpad units, e.g. "swipe 3 -400 0" (left),
#                              "swipe 3 0 -300" (up). Your own touchpad cannot
#                              send multi-finger gestures into the VM window.
#   ./try.sh tap               one-finger tap on the virtual touchpad
#   ./try.sh screenshot [FILE] save the VM screen (PNG)
#   ./try.sh ssh [COMMAND]     shell (or one command) in the VM as the test user
#   ./try.sh stop              shut the VM down and delete its disk
#
# Login: tester / cocontest1 (sudo works with the same password).
# Uses the newest ../cocon/dist/cocon_*.deb and ../gooseberry-desktop/dist
# packages; build those first. Nothing is installed on this computer.
# Environment as in run.sh (WORK, MEM, CPUS, BROWSER).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-/var/tmp/gooseberry-vm}"
ENVF="$WORK/try.env"

running() {
  [ -f "$ENVF" ] || return 1
  # shellcheck disable=SC1090
  . "$ENVF"
  kill -0 "$TRY_PID" 2>/dev/null
}

need_vm() {
  running || { echo "No VM running: start one with ./try.sh"; exit 1; }
}

vssh() {
  ssh -i "$TRY_KEY" -p "$TRY_SSH_PORT" -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 \
    "$TRY_USER@127.0.0.1" "$@"
}

cmd="${1:-start}"
[ $# -gt 0 ] && shift
case "$cmd" in
  start)
    if running; then
      echo "A VM is already running (pid $TRY_PID). Use ./try.sh stop first."
      exit 1
    fi
    echo "Booting a fresh VM and installing the packages (about 10 minutes)."
    echo "Its window opens now; wait for the login screen before typing."
    GUI=1 MANUAL=1 "$HERE/run.sh" --desktop "$@" || {
      echo "Setup failed: see the newest $WORK/results-*/run.log"; exit 1; }
    . "$ENVF"
    cat <<EOF

VM ready. Log in on its window: $TRY_USER / $TRY_PASS
  ./try.sh swipe 3 -400 0     next desktop      ./try.sh swipe 3 400 0   previous
  ./try.sh swipe 3 0 -300     overview / apps   ./try.sh swipe 3 0 300   close
  ./try.sh screenshot         save the screen   ./try.sh ssh             shell
  ./try.sh stop               shut down and delete the VM
EOF
    ;;
  swipe)
    need_vm
    [ $# -ge 3 ] || { echo "Usage: ./try.sh swipe N DX DY"; exit 2; }
    vssh "echo 'swipe $1 $2 $3' > /tmp/vtp.fifo"
    ;;
  tap)
    need_vm
    vssh "echo tap > /tmp/vtp.fifo"
    ;;
  screenshot)
    need_vm
    f="$(realpath -m "${1:-gooseberry-$(date +%H%M%S).png}")"
    python3 "$HERE/qmp.py" "$TRY_QMP" screendump "$f" && echo "$f"
    ;;
  ssh)
    need_vm
    vssh -t "$@"
    ;;
  stop)
    if running; then
      python3 "$HERE/qmp.py" "$TRY_QMP" quit >/dev/null 2>&1 || kill "$TRY_PID"
      for _ in 1 2 3 4 5; do kill -0 "$TRY_PID" 2>/dev/null || break; sleep 1; done
    fi
    if [ -f "$ENVF" ]; then
      . "$ENVF"
      rm -rf "$TRY_RUN"
      rm -f "$ENVF"
    fi
    echo "Stopped."
    ;;
  *)
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
