#!/bin/bash
# Screenshots for the home page: boots a fresh VM with the newest packages
# (run.sh --desktop with MANUAL=1), sets the screen to 1920x1080, stages a
# few scenes and saves them, then shuts the VM down.
#
#   ./site-shots.sh [OUTDIR]     default $WORK/site-shots-<date>
#
# Scenes (all at 1920x1080):
#   desktop        mixed mode (the default): Files in Pictures, Terminal
#                  with fastfetch (Gooseberry logo), Image Viewer with the
#                  dark wallpaper
#   desktop-light  light mode: Text Editor with a note, Files in Documents
#   desktop-dark   dark mode: Terminal with fastfetch, Image Viewer
#   browser        mixed mode: GNOME Web on the Gooseberry OS home page,
#                  Files in Pictures beside it
#   welcome        the Welcome tour (look page: modes and accent colours)
#   profiles       the Welcome tour: "What will you use it for?"
#   features       Optional Features (Welcome)
#   quick          dark mode: the quick settings of the top bar
#   apps           the app grid over the desktop
#   locked         the lock screen
# SITE_URL is the page the browser scene opens (default the live site;
# http://10.0.2.2:PORT/ reaches a server on the host, for a new design).
# Pictures holds the real Gooseberry wallpapers (gooseberry-theme); the
# Image Viewer always opens the dark one. Everything shown is the real session: no editing.
# The greeter keeps the size it started with, so the 1280x800 greeter
# and boot splash screenshots of run.sh are used for those.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-/var/tmp/gooseberry-vm}"
OUTDIR="${1:-$WORK/site-shots-$(date +%Y%m%d-%H%M%S)}"
ENVF="$WORK/site-shots.env"
W=1920 H=1080
SITE_URL="${SITE_URL:-https://gooseberryos.org/}"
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

# a neutral host name in the shell prompt and a neutral user name
vsudo "hostnamectl hostname gooseberry; sed -i 's/cocon-test/gooseberry/g' /etc/hosts; \
  chfn -f 'Sam Green' $TRY_USER" >/dev/null 2>&1
# fastfetch for the terminal scene (needs the network; free -h otherwise)
vsudo "apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -y -q fastfetch" >"$OUTDIR/apt.log" 2>&1

# ---------- log in ----------
qmp type "$TRY_PASS\\n"
wait_for 60 vssh "pgrep -u $TRY_USER -x cocon-panel" || { echo "no session"; exit 1; }
sleep 8
vx "xrandr -s ${W}x${H}" >/dev/null 2>&1
# cocon-dash keeps the layout of the size it started with: restart it
vx "pkill -x cocon-dash; sleep 1; (setsid cocon-dash --daemon >/dev/null 2>&1 &)" >/dev/null 2>&1
vx "pkill -x cocon-welcome; pkill -f '^/usr/bin/python3 /usr/bin/gooseberry-welcome'; pkill -x cocon-lock-watc; xset s off -dpms" >/dev/null 2>&1

# ---------- content: pictures, documents ----------
vssh "xdg-user-dirs-update 2>/dev/null; mkdir -p Documents Music Pictures Videos Downloads Projects; \
  for f in /usr/share/backgrounds/gooseberry/gooseberry-*.jpg; do b=\${f##*/gooseberry-}; cp \$f Pictures/\$b; done" >/dev/null 2>&1
vssh "cat > Documents/weekend-trip.md" <<'NOTE'
# Weekend trip

## Saturday
- Train at 8:40, platform 3
- Walk the ridge path to the lake (about 12 km)
- Lunch by the old mill

## Sunday
- Sunrise from the hill, if the sky is clear
- Market in town: gooseberries, bread, cheese
- Back home by 18:00

## Pack
- Rain jacket, water bottle, camera
- Charger and a paper map
NOTE
vssh "printf 'Ideas for the garden\n' > Documents/garden.txt; printf 'Budget\n' > Documents/budget.txt; \
  printf 'Reading list\n' > Documents/reading-list.txt" >/dev/null 2>&1
sleep 4

# open a program, print the id of its first new window
START='before=$(wmctrl -l | cut -d" " -f1 | sort)
nohup sh -c "$1" >/dev/null 2>&1 &
for i in $(seq 1 200); do
  new=$(comm -13 <(echo "$before") <(wmctrl -l | cut -d" " -f1 | sort) | head -1)
  [ -n "$new" ] && { sleep 1; echo $((new)); exit 0; }
  sleep 0.1
done'
vssh "cat > /tmp/start.sh" <<<"$START"
open_win() { vx "bash /tmp/start.sh $(printf '%q' "$1")"; }
place() { vx "xdotool windowsize $1 $2 $3 windowmove $1 $4 $5" >/dev/null 2>&1; }
close_all() { for w in "$@"; do vx "xdotool windowclose $w" >/dev/null 2>&1; done; sleep 2; }
# pointer out of the way: no hover effect or tooltip in the pictures
pointer_away() { vx "xdotool mousemove 1918 1078" >/dev/null 2>&1; sleep 2; }
theme() { vx "cocon-ctrl --theme $1" >/dev/null 2>&1; sleep 8; }

# fastfetch's fields for the terminal scenes (the dark one hides the logo)
FF_FIELDS='title:separator:os:kernel:de:wm:theme:icons:font:terminal:memory:disk:break:colors'

# ---------- desktop: mixed mode, Files, Terminal with fastfetch, Image Viewer ----------
FILES=$(open_win "cocon-files \$HOME/Pictures")
place "$FILES" 900 500 130 110
VIEW=$(open_win "cocon-image \$HOME/Pictures/dark.jpg")
# the picture area 16:9 (GTK adds 24+24 px of shadow at the sides, 48 at top and bottom with the header)
place "$VIEW" 820 530 420 505
TERM_ID=$(open_win "x-terminal-emulator")
place "$TERM_ID" 900 470 960 80
sleep 1
if vssh "command -v fastfetch" >/dev/null 2>&1; then
  vx "xdotool type --delay 30 'clear; fastfetch -s $FF_FIELDS'; xdotool key Return"
else
  vx "xdotool type --delay 30 'free -h'; xdotool key Return"
fi
pointer_away
shot desktop
close_all "$FILES" "$VIEW" "$TERM_ID"

# ---------- light mode: Text Editor and Files ----------
theme light
FILES=$(open_win "cocon-files \$HOME/Documents")
place "$FILES" 900 560 160 110
EDIT=$(open_win "cocon-edit \$HOME/Documents/weekend-trip.md")
place "$EDIT" 880 700 880 300
pointer_away
shot desktop-light
close_all "$FILES" "$EDIT"

# ---------- dark mode: Terminal and Image Viewer ----------
theme dark
VIEW=$(open_win "cocon-image \$HOME/Pictures/dark.jpg")
place "$VIEW" 940 620 160 110
TERM_ID=$(open_win "x-terminal-emulator")
place "$TERM_ID" 860 540 960 470
sleep 1
if vssh "command -v fastfetch" >/dev/null 2>&1; then
  vx "xdotool type --delay 30 'clear; fastfetch --logo none -s $FF_FIELDS'; xdotool key Return"
else
  vx "xdotool type --delay 30 'free -h'; xdotool key Return"
fi
pointer_away
shot desktop-dark
close_all "$VIEW" "$TERM_ID"

# ---------- quick settings (dark mode) ----------
VIEW=$(open_win "cocon-image \$HOME/Pictures/dark.jpg")
place "$VIEW" 1100 700 300 200
vx "cocon-ctrl --toggle" >/dev/null 2>&1
sleep 3
pointer_away
shot quick
vx "cocon-ctrl --toggle" >/dev/null 2>&1
close_all "$VIEW"

# ---------- browser (mixed mode): GNOME Web and Files ----------
theme mixed
WEB=$(open_win "epiphany-browser $SITE_URL")
place "$WEB" 1240 860 120 90
# the page title shows once it has loaded; then its pictures
for _ in $(seq 30); do
  vx "xdotool getwindowname $WEB" 2>/dev/null | grep -q "Gooseberry OS" && break
  sleep 2
done
sleep 6
FILES=$(open_win "cocon-files \$HOME/Pictures")
place "$FILES" 760 500 1080 500
vx "xdotool windowactivate $WEB" >/dev/null 2>&1
pointer_away
shot browser
close_all "$WEB" "$FILES"

# ---------- Welcome: the look page, then Optional Features ----------
WEL=$(open_win "gooseberry-welcome")
vx "xdotool windowactivate $WEL; sleep 0.5; xdotool key Return" >/dev/null 2>&1
sleep 2
pointer_away
shot welcome
vx "xdotool windowactivate $WEL; sleep 0.5; xdotool key Return" >/dev/null 2>&1
sleep 2
pointer_away
shot profiles
close_all "$WEL"
WEL=$(open_win "gooseberry-welcome --features")
sleep 2
pointer_away
shot features
close_all "$WEL"

# ---------- the app grid (mixed mode) ----------
vx "cocon-dash --toggle" >/dev/null 2>&1
sleep 8      # the icons are loaded after the dash shows
pointer_away
shot apps
vx "cocon-dash --hide" >/dev/null 2>&1
sleep 2

# ---------- lock screen ----------
vx "(cocon-lock >/dev/null 2>&1 &)"
sleep 4
shot locked
qmp type "$TRY_PASS\\n"
sleep 3

log "Done: $OUTDIR"
ls -1 "$OUTDIR"/*.png
