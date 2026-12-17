#!/bin/bash
# Test of the hardware test stick in a throwaway KVM virtual machine: the
# stick image (make-test-stick.sh: the ISO plus the GBREPORTS partition)
# is plugged in as a USB disk of a UEFI PC with Secure Boot on; the boot
# menu's "Test this computer" entry is chosen, the questions of
# gooseberry-hwtest are answered (keys pressed as a person would), suspend
# and resume run, and the report is read back from the stick's partition
# after the VM is off. Nothing is changed on the host.
#
# Usage: ./hwtest-vm.sh [stick.img | ISO]
#   (default: the newest ../gooseberry-live/dist/*-stick.img; an ISO is
#   turned into a stick image first)
# Environment: WORK, MEM=3072, CPUS=2, SECBOOT=1 (0: UEFI without Secure
#   Boot), GUI=1 (watch the VM), KEEP=1, SHOW=0, HOLD=1 (stop after the
#   ssh access and keep the VM for an hour)
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
LIVEDIR="$(dirname "$HERE")/gooseberry-live"
SRC="${1:-$(ls -t "$LIVEDIR"/dist/*-stick.img 2>/dev/null | head -1)}"
[ -f "$SRC" ] || { echo "No stick image (give its path, or an ISO)"; exit 2; }
if [ "${SRC%.iso}" != "$SRC" ]; then
	"$LIVEDIR/make-test-stick.sh" "$SRC" >/dev/null || exit 1
	ISO="$SRC"; SRC="${SRC%.iso}-stick.img"
else
	ISO="${SRC%-stick.img}.iso"
fi
WORK="${WORK:-/var/tmp/gooseberry-vm}"
MEM="${MEM:-3072}"; CPUS="${CPUS:-2}"
LIVE_USER=gooseberry
STAMP="$(date +%Y%m%d-%H%M%S)"
RUN="$WORK/hwrun-$STAMP"; OUT="$WORK/hwtest-results-$STAMP"
mkdir -p "$RUN/www" "$OUT"
REPORT="$OUT/report.txt"; QMP_SOCK="$RUN/qmp.sock"; KEY="$RUN/id_ed25519"
PASSED=0; FAILED=0
log()  { echo "[$(date +%T)] $*" | tee -a "$OUT/run.log"; }
pass() { PASSED=$((PASSED+1)); echo "PASS  $1${2:+  ($2)}" | tee -a "$REPORT"; }
fail() { FAILED=$((FAILED+1)); echo "FAIL  $1${2:+  ($2)}" | tee -a "$REPORT"; }
check() { local name="$1"; shift; if "$@" >>"$OUT/run.log" 2>&1; then pass "$name"; else fail "$name"; fi; }
wait_for() { local t=$1; shift; local end=$((SECONDS+t)); until "$@" >/dev/null 2>&1; do
  [ $SECONDS -ge $end ] && return 1; sleep 3; done; }
qmp() { python3 "$HERE/qmp.py" "$QMP_SOCK" "$@"; }
shot() { qmp screendump "$OUT/$1.png" && log "screenshot $1.png"; }
free_port() { python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])'; }
SSH_PORT=$(free_port); PROXY_PORT=$(free_port); HTTP_PORT=$(free_port)
SSH_OPTS=(-i "$KEY" -p "$SSH_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5)
vssh() { ssh "${SSH_OPTS[@]}" "$LIVE_USER@127.0.0.1" "$@"; }
SESSION_ENV='p=$(pgrep -u $(id -u) -nx cocon-panel);
  while IFS= read -r -d "" v; do case "$v" in DISPLAY=*|XAUTHORITY=*|DBUS_SESSION_BUS_ADDRESS=*|XDG_*|PATH=*) export "$v";; esac; done < /proc/$p/environ;'
vx() { vssh "$SESSION_ENV $*"; }
lively() { python3 - "$OUT/$1.png" <<'PY'
import sys
from PIL import Image, ImageStat
im = Image.open(sys.argv[1]).convert('L')
sys.exit(0 if ImageStat.Stat(im).stddev[0] > 8 else 1)
PY
}
QEMU_PID=""; HTTP_PID=""; PROXY_PID=""
cleanup() {
  [ -n "$HTTP_PID" ] && kill "$HTTP_PID" 2>/dev/null
  [ -n "$PROXY_PID" ] && kill "$PROXY_PID" 2>/dev/null
  [ -n "$QEMU_PID" ] && { qmp quit >/dev/null 2>&1 || kill "$QEMU_PID" 2>/dev/null; wait "$QEMU_PID" 2>/dev/null; }
  QEMU_PID=""
}
trap 'cleanup; exit 130' INT TERM
finish() {
  cleanup
  [ "${KEEP:-0}" != 1 ] && rm -f "$RUN/stick.img"
  echo >> "$REPORT"; echo "Result: $PASSED passed, $FAILED failed" | tee -a "$REPORT"
  python3 "$HERE/gallery.py" "$OUT" >/dev/null 2>&1 && echo "Screenshots: $OUT/index.html"
  [ "${SHOW:-1}" = 1 ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && xdg-open "$OUT/index.html" >/dev/null 2>&1 &
  [ "$FAILED" = 0 ]
}
{ echo "Hardware test stick VM test $STAMP"; echo "Image: $(basename "$SRC")"; echo; } > "$REPORT"

# ---------- the image ----------
if [ -f "$ISO" ]; then
  # GRUB is the boot menu for BIOS and UEFI alike
  check "boot menu has the Test this computer entry" \
    bash -c "7z x -so '$ISO' boot/grub/grub.cfg | grep -A1 'menuentry \"Test this computer\"' | grep -q 'gooseberry.hwtest'"
fi
check "stick image has the GBREPORTS partition" bash -c "/usr/sbin/sfdisk -d '$SRC' | grep -q 'name=\"GBREPORTS\"'"
cp --sparse=always "$SRC" "$RUN/stick.img"

# ssh into the live system for the test (typed at a text console, as in
# iso-test.sh); apt through the host's caching proxy
ssh-keygen -q -t ed25519 -N '' -f "$KEY"
cp "$KEY.pub" "$RUN/www/key.pub"
cat > "$RUN/www/a" <<EOF
#!/bin/sh
export DEBIAN_FRONTEND=noninteractive
P="-o Acquire::http::Proxy=http://10.0.2.2:$PROXY_PORT"
apt-get \$P update -q >/tmp/agent.log 2>&1
apt-get \$P install -y -q openssh-server xdotool >>/tmp/agent.log 2>&1
install -d -m 700 -o $LIVE_USER -g $LIVE_USER /home/$LIVE_USER/.ssh
curl -fsS http://10.0.2.2:$HTTP_PORT/key.pub > /home/$LIVE_USER/.ssh/authorized_keys
chown $LIVE_USER: /home/$LIVE_USER/.ssh/authorized_keys
systemctl start ssh
EOF
python3 -m http.server "$HTTP_PORT" --bind 127.0.0.1 --directory "$RUN/www" >"$RUN/http.log" 2>&1 &
HTTP_PID=$!
python3 "$HERE/aptproxy.py" "$PROXY_PORT" "${APT_CACHE:-$WORK/apt-cache}" >"$RUN/aptproxy.log" 2>&1 &
PROXY_PID=$!

# ---------- the PC: UEFI, Secure Boot, the stick on USB ----------
if [ "${SECBOOT:-1}" = 1 ]; then
  cp /usr/share/OVMF/OVMF_VARS_4M.ms.fd "$RUN/ovmf-vars.fd" || { echo "OVMF missing"; exit 2; }
  FW_OPT=(-machine q35,smm=on -global driver=cfi.pflash01,property=secure,value=on
          -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd
          -drive if=pflash,format=raw,file="$RUN/ovmf-vars.fd")
else
  cp /usr/share/OVMF/OVMF_VARS_4M.fd "$RUN/ovmf-vars.fd" || { echo "OVMF missing"; exit 2; }
  FW_OPT=(-machine q35 -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd
          -drive if=pflash,format=raw,file="$RUN/ovmf-vars.fd")
fi
DISPLAY_OPT=(-display none); [ "${GUI:-0}" = 1 ] && DISPLAY_OPT=(-display gtk,grab-on-hover=on)
log "Booting the stick (UEFI, Secure Boot ${SECBOOT:-1})"
rm -f "$QMP_SOCK"
qemu-system-x86_64 -name gooseberry-hwtest -enable-kvm -cpu host -m "$MEM" -smp "$CPUS" \
  "${FW_OPT[@]}" -global ICH9-LPC.disable_s3=0 \
  -device qemu-xhci,id=xhci -drive if=none,id=stick,format=raw,file="$RUN/stick.img" \
  -device usb-storage,bus=xhci.0,drive=stick,removable=on,bootindex=0 \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:"$SSH_PORT"-:22 \
  -vga none -device VGA,edid=on,xres=1280,yres=800 -device usb-tablet,bus=xhci.0 "${DISPLAY_OPT[@]}" \
  -audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0 \
  -qmp unix:"$QMP_SOCK",server=on,wait=off -serial file:"$OUT/serial.log" &
QEMU_PID=$!
wait_for 20 test -S "$QMP_SOCK"

# the boot menu: wait for the green logo, then the second entry
menu_up() { qmp screendump "$OUT/00-boot-menu.png" >/dev/null 2>&1 && python3 -c "
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert('RGB'); w, h = im.size
box = im.crop((w // 2 - 80, 0, w // 2 + 80, h // 3))
sys.exit(0 if sum(1 for r, g, b in box.getdata() if g > 150 and g > r + 30 and g > b + 30) > 400 else 1)" "$OUT/00-boot-menu.png"; }
for _ in $(seq 60); do menu_up && break; sleep 1; done
qmp key down >/dev/null; sleep 1
shot 00-boot-menu
check "the stick boots to the Gooseberry boot menu (USB, Secure Boot)" menu_up
qmp key ret >/dev/null
sleep 60
for _ in $(seq 40); do shot 01-hwtest-started >/dev/null 2>&1; lively 01-hwtest-started && break; sleep 5; done
sleep 20; shot 01-hwtest-started

log "ssh into the live system (typed at tty3)"
qmp key ctrl+alt+f3 >/dev/null; sleep 4
qmp type "$LIVE_USER\n" >/dev/null; sleep 3
qmp type "live\n" >/dev/null; sleep 4
qmp type "curl -fsSo /tmp/a http://10.0.2.2:$HTTP_PORT/a && sudo sh /tmp/a; clear; exit\n" >/dev/null
if wait_for 300 vssh true; then pass "live system reachable (test ssh)"
else fail "live system reachable (test ssh)"; shot 02-console; finish; exit 1; fi
vssh "sudo chvt \$(sudo sh -c 'ps -o tty= -C Xorg' | sed -n 's/tty//p' | head -1)" >/dev/null 2>&1; sleep 3
if [ "${HOLD:-0}" = 1 ]; then   # debugging: keep the VM, ssh with the printed command
  echo "ssh ${SSH_OPTS[*]} $LIVE_USER@127.0.0.1" > "$RUN/ssh-command"
  log "HOLD: $RUN/ssh-command"; sleep 3600; finish; exit
fi

check "the boot entry passed gooseberry.hwtest to the kernel" vssh "grep -qw gooseberry.hwtest /proc/cmdline"
check "the hardware test opened in a terminal window by itself" \
  vx "xdotool search --name '^Hardware Test\$' | grep -q ."
check "Hardware Test is in the app grid" vssh "grep -qx 'Name=Hardware Test' /usr/share/applications/gooseberry-hwtest.desktop"
check "the GBREPORTS partition of the stick is there" vssh "test -b /dev/disk/by-label/GBREPORTS"

# ---------- the questions ----------
question() { vssh 'cat /tmp/gooseberry-hwtest.*.question 2>/dev/null | head -1'; }
asks() { question | grep -qiE "$1"; }
focus() { vx "xdotool search --name '^Hardware Test\$' windowactivate --sync" >/dev/null 2>&1; sleep 0.5; }
answer() { # answer PATTERN TEXT SHOT
  if wait_for "${4:-180}" asks "$1"; then
    sleep 1; shot "$3"; focus; qmp type "$2" >/dev/null; return 0
  fi
  log "question '$1' did not come (now: $(question))"; shot "$3"; return 1
}
check "asks whether the picture looks right" answer 'picture' 'y\n' 03-question-picture
check "plays the speaker test and asks about it" answer 'hear' 'y\n' 04-question-speakers
# no backlight in the VM: the brightness question is left out by itself
if wait_for 120 asks 'volume-key'; then
  shot 05-volume-key; focus; qmp key volumeup >/dev/null
  pass "asks for a volume key"
else fail "asks for a volume key"; fi
check "asks before the suspend test" answer 'suspend' 'y\n' 06-question-suspend
log "suspend and resume"
sleep 15
if ! wait_for 60 vssh true; then
  # QEMU's RTC alarm may not wake every firmware: a power button press then
  log "no wake-up by the RTC alarm after 75 s: system_wakeup"; echo "note: woken by system_wakeup" >> "$REPORT"
  qmp cmd system_wakeup >/dev/null 2>&1
fi
check "the computer is back after the suspend test" wait_for 90 vssh true
check "asks about the desktop after waking up" answer 'after waking' 'y\n' 07-question-resume 120
check "the test finishes" answer 'close' '' 08-hwtest-done 120
cleanup

# ---------- the report, read from the stick image ----------
start=$(/usr/sbin/sfdisk -d "$RUN/stick.img" | sed -n 's/.*start= *\([0-9]*\),.*name="GBREPORTS".*/\1/p')
size=$(/usr/sbin/sfdisk -d "$RUN/stick.img" | sed -n 's/.*size= *\([0-9]*\),.*name="GBREPORTS".*/\1/p')
dd if="$RUN/stick.img" of="$RUN/reports.img" bs=512 skip="$start" count="$size" status=none
mkdir -p "$OUT/stick"; (cd "$OUT/stick" && 7z x -y "$RUN/reports.img" >/dev/null 2>&1)
rm -f "$RUN/reports.img"
R="$(ls -d "$OUT"/stick/*-live-* 2>/dev/null | head -1)"
check "a report folder was saved on the stick's GBREPORTS partition" test -f "$R/report.txt"
[ -f "$R/report.txt" ] && cp "$R/report.txt" "$OUT/hardware-report.txt"
[ -f "$R/screenshot.png" ] && cp "$R/screenshot.png" "$OUT/09-report-screenshot.png"
rep() { grep -qE "$1" "$R/report.txt"; }
check "report: Secure Boot seen as on" rep '^PASS  Secure Boot is on'
check "report: every PCI device has a driver" rep '^PASS  Every PCI device has a driver'
check "report: no missing firmware" rep '^PASS  No missing firmware'
check "report: sound output found" rep '^PASS  Sound output found'
check "report: speakers answered" rep '^PASS  Speakers \(tester\)'
check "report: the volume key changed the volume" rep '^PASS  Volume keys work'
check "report: suspended and woke up" rep '^PASS  Suspended and woke up'
check "report: the desktop after resume answered" rep '^PASS  Desktop after resume \(tester\)'
check "report: summary line" rep '^[0-9]+ passed, [0-9]+ warnings, [0-9]+ failed, [0-9]+ skipped$'
check "report: raw data saved (devices, kernel log)" test -s "$R/raw/devices-pci.txt" -a -s "$R/raw/kernel-log.txt"
check "report: a screenshot of the desktop" test -s "$R/screenshot.png"
check "report: no MAC address in any file" bash -c "! grep -rqiE '([0-9a-f]{2}:){5}[0-9a-f]{2}' '$R' --exclude=screenshot.png"
grep -E '^(PASS|WARN|FAIL|SKIP|INFO)' "$R/report.txt" 2>/dev/null | sed 's/^/    /' >> "$OUT/run.log"
finish
