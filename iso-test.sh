#!/bin/bash
# Test of the Gooseberry OS ISO in a throwaway KVM virtual machine:
#   1. boot the ISO (live session, automatic login), check the desktop;
#   2. install it on the empty virtual disk with Calamares, driven by
#      xdotool through a temporary ssh access to the live system;
#   3. boot the installed system, log in through the greeter, check it.
# Nothing is changed on the host. Screenshots and report in
# $WORK/iso-results-STAMP (index.html opened at the end, as run.sh does).
#
# Usage: ./iso-test.sh [path/to/gooseberry-os.iso]
#   (default: the newest ../gooseberry-live/dist/*.iso)
#
# Environment: WORK, MEM=3072, CPUS=2, UEFI=1 (OVMF instead of BIOS),
#   GUI=1 (watch the VM), KEEP=1, SHOW=0 (no browser at the end)
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ISO="${1:-$(ls -t "$(dirname "$HERE")"/gooseberry-live/dist/*.iso 2>/dev/null | head -1)}"
[ -f "$ISO" ] || { echo "No ISO (give its path)"; exit 2; }
WORK="${WORK:-/var/tmp/gooseberry-vm}"
MEM="${MEM:-3072}"; CPUS="${CPUS:-2}"
USER_NAME=gooseberry; USER_PASS=tour; LIVE_USER=gooseberry
STAMP="$(date +%Y%m%d-%H%M%S)"
RUN="$WORK/isorun-$STAMP"; OUT="$WORK/iso-results-$STAMP"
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
SSH_PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
HTTP_PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
SSH_OPTS=(-i "$KEY" -p "$SSH_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5)
vssh() { ssh "${SSH_OPTS[@]}" "$LIVE_USER@127.0.0.1" "$@"; }
SESSION_ENV='p=$(pgrep -u $(id -u) -nx cocon-panel);
  while IFS= read -r -d "" v; do case "$v" in DISPLAY=*|XAUTHORITY=*|DBUS_SESSION_BUS_ADDRESS=*|XDG_*|PATH=*) export "$v";; esac; done < /proc/$p/environ;'
vx() { vssh "$SESSION_ENV $*"; }
# a screenshot shows a picture or a desktop, not a flat colour
lively() { python3 - "$OUT/$1.png" <<'PY'
import sys
from PIL import Image, ImageStat
im = Image.open(sys.argv[1]).convert('L')
sys.exit(0 if ImageStat.Stat(im).stddev[0] > 8 else 1)
PY
}

QEMU_PID=""; HTTP_PID=""
cleanup() {
  [ -n "$HTTP_PID" ] && kill "$HTTP_PID" 2>/dev/null
  [ -n "$QEMU_PID" ] && [ "${KEEP:-0}" != 1 ] && { qmp quit >/dev/null 2>&1 || kill "$QEMU_PID" 2>/dev/null; }
  QEMU_PID=""
}
trap 'cleanup; exit 130' INT TERM
finish() {
  echo >> "$REPORT"; echo "Result: $PASSED passed, $FAILED failed" | tee -a "$REPORT"
  python3 "$HERE/gallery.py" "$OUT" >/dev/null 2>&1 && echo "Screenshots: $OUT/index.html"
  [ "${SHOW:-1}" = 1 ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && xdg-open "$OUT/index.html" >/dev/null 2>&1 &
  [ "$FAILED" = 0 ]
}

echo "Gooseberry OS ISO test $STAMP" > "$REPORT"
echo "ISO: $(basename "$ISO") ($(du -h "$ISO" | cut -f1))" >> "$REPORT"
FW=BIOS; [ "${UEFI:-0}" = 1 ] && FW=UEFI
echo "VM: $MEM MiB, $CPUS CPUs, $FW" >> "$REPORT"; echo >> "$REPORT"
size=$(stat -c %s "$ISO")
if [ "$size" -lt $((2200 * 1024 * 1024)) ]; then pass "ISO size under 2.2 GB" "$((size / 1048576)) MiB"
else fail "ISO size under 2.2 GB" "$((size / 1048576)) MiB"; fi
if [ -f "$ISO.sha256" ]; then check "ISO checksum file matches" bash -c "cd '$(dirname "$ISO")' && sha256sum -c '$(basename "$ISO").sha256'"; fi

ssh-keygen -q -t ed25519 -N '' -f "$KEY"
cp "$KEY.pub" "$RUN/www/key.pub"
# typed at a text console of the live system: ssh for the test, as root
cat > "$RUN/www/a" <<EOF
#!/bin/sh
export DEBIAN_FRONTEND=noninteractive
apt-get update -q >/tmp/agent.log 2>&1
apt-get install -y -q openssh-server >>/tmp/agent.log 2>&1
install -d -m 700 -o $LIVE_USER -g $LIVE_USER /home/$LIVE_USER/.ssh
curl -fsS http://10.0.2.2:$HTTP_PORT/key.pub > /home/$LIVE_USER/.ssh/authorized_keys
chown $LIVE_USER: /home/$LIVE_USER/.ssh/authorized_keys
systemctl start ssh
EOF
python3 -m http.server "$HTTP_PORT" --bind 127.0.0.1 --directory "$RUN/www" >"$RUN/http.log" 2>&1 &
HTTP_PID=$!

qemu-img create -q -f qcow2 "$RUN/disk.qcow2" 24G
FW_OPT=()
if [ "${UEFI:-0}" = 1 ]; then
  cp /usr/share/OVMF/OVMF_VARS_4M.fd "$RUN/ovmf-vars.fd" || { echo "OVMF missing"; exit 2; }
  FW_OPT=(-drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd
          -drive if=pflash,format=raw,file="$RUN/ovmf-vars.fd")
fi
DISPLAY_OPT=(-display none); [ "${GUI:-0}" = 1 ] && DISPLAY_OPT=(-display gtk,grab-on-hover=on)
vm() {   # vm cdrom|disk
  local boot=(-drive file="$RUN/disk.qcow2",if=virtio,format=qcow2)
  [ "$1" = cdrom ] && boot+=(-cdrom "$ISO" -boot d)
  rm -f "$QMP_SOCK"
  qemu-system-x86_64 -name gooseberry-iso-test -enable-kvm -cpu host -m "$MEM" -smp "$CPUS" \
    "${FW_OPT[@]}" "${boot[@]}" \
    -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:"$SSH_PORT"-:22 \
    -vga none -device VGA,edid=on,xres=1280,yres=800 -usb -device usb-tablet "${DISPLAY_OPT[@]}" \
    -audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0 \
    -qmp unix:"$QMP_SOCK",server=on,wait=off -serial file:"$OUT/serial-$1.log" &
  QEMU_PID=$!
  wait_for 20 test -S "$QMP_SOCK"
}

# ---------- 1. live session ----------
log "Booting the ISO"
vm cdrom
sleep 8; shot 00-iso-boot-menu
qmp key ret >/dev/null 2>&1      # the first menu entry, without waiting
sleep 60
for i in $(seq 40); do shot 01-live-desktop >/dev/null 2>&1; lively 01-live-desktop && break; sleep 5; done
sleep 25; shot 01-live-desktop
check "live session starts (automatic login, a desktop on screen)" lively 01-live-desktop

log "ssh into the live system (typed at tty3)"
qmp key ctrl+alt+f3 >/dev/null; sleep 4
qmp type "$LIVE_USER\n" >/dev/null; sleep 3
qmp type "live\n" >/dev/null; sleep 4
shot 02-live-console
qmp type "curl -fsSo /tmp/a http://10.0.2.2:$HTTP_PORT/a && sudo sh /tmp/a\n" >/dev/null
if wait_for 300 vssh true; then pass "live system reachable (test ssh)"
else fail "live system reachable (test ssh)"; shot 02b-live-console; cleanup; finish; exit 1; fi
qmp key ctrl+alt+f1 >/dev/null 2>&1; sleep 1
vssh "sudo chvt \$(sudo sh -c 'ps -o tty= -C Xorg' | sed -n 's/tty//p' | head -1) 2>/dev/null" >/dev/null 2>&1; sleep 3

check "the live user is $LIVE_USER, logged in by cocon-dm" \
  vssh "loginctl list-sessions --no-legend | grep -q ' $LIVE_USER .*seat0' && pgrep -u $LIVE_USER -x cocon-panel"
for p in cocon-session cocon-panel cocon-dock picom; do check "$p running in the live session" vssh "pgrep -u $LIVE_USER -x $p"; done
check "Gooseberry packages installed" vssh "dpkg -s gooseberry-desktop gooseberry-welcome cocon | grep -c '^Status: install ok installed' | grep -qx 3"
check "the installer is on the live dock" vssh "head -1 ~/.config/cocon/favorites | grep -qx calamares-install-debian.desktop"
check "the installer launcher is named Install Gooseberry OS" \
  vssh "grep -qx 'Name=Install Gooseberry OS' /usr/share/gooseberry/applications/calamares-install-debian.desktop"
check "no floppy driver in the image" vssh '! ls /usr/lib/modules/*/kernel/drivers/block/floppy.ko* 2>/dev/null | grep -q .'
check "Plymouth theme is gooseberry" vssh "[ \"\$(/usr/sbin/plymouth-set-default-theme)\" = gooseberry ]"
check "PipeWire sound in the live session" vx "pactl info | grep -q 'on PipeWire'"
check "NetworkManager is online" vssh "nmcli -t -f STATE general | grep -qx connected"
USED=$(vssh "awk '/^MemTotal:/{t=\$2} /^MemAvailable:/{a=\$2} END{print int((t-a)/1024)}' /proc/meminfo")
vssh "free -m; ps -eo rss,comm --sort=-rss | head -25" > "$OUT/memory-live.txt" 2>&1
log "live session memory used: $USED MiB"
vx "pkill -f '^/usr/bin/python3 /usr/bin/gooseberry-welcome'" >/dev/null 2>&1; sleep 2
shot 03-live-desktop-clean

# ---------- 2. install with Calamares ----------
log "Installing with Calamares"
# test-only answers: erase the disk, the user's names (Calamares presets)
vssh "sudo sh -c 'cat > /etc/calamares/modules/partition.conf'" <<'EOF'
---
efiSystemPartition: "/boot/efi"
initialPartitioningChoice: erase
initialSwapChoice: file
userSwapChoices: [ none, file ]
defaultFileSystemType: "ext4"
availableFileSystemTypes: [ "ext4", "btrfs" ]
EOF
vssh "sudo sh -c 'cat >> /etc/calamares/modules/users.conf'" <<EOF
presets:
    fullName:
        value: "Gooseberry Tester"
        editable: true
    loginName:
        value: "$USER_NAME"
        editable: true
EOF
vx "xhost +si:localuser:root >/dev/null; sudo -E sh -c 'mv /etc/fstab /etc/fstab.orig.calamares; calamares -d >/tmp/calamares.log 2>&1 &'" >/dev/null 2>&1
cal_win() { vx "xdotool search --onlyvisible --class calamares | head -1" | grep -q .; }
if wait_for 60 cal_win; then pass "Calamares opens"; else fail "Calamares opens"; fi
sleep 5; shot 10-cal-welcome
calkey() { vx "xdotool search --onlyvisible --class calamares windowactivate --sync key --clearmodifiers $1" >/dev/null 2>&1; sleep "${2:-3}"; }
calkey alt+n; shot 11-cal-location
calkey alt+n; shot 12-cal-keyboard
calkey alt+n 5; shot 13-cal-partition
calkey alt+n 3; shot 14-cal-users
# users page: full name and login preset; the focus is in the full name
# field: Tab to the computer name, then the two password fields
vx "xdotool search --onlyvisible --class calamares windowactivate --sync key Tab Tab sleep 0.3 type --delay 40 '$USER_PASS'" >/dev/null 2>&1
vx "xdotool key Tab sleep 0.3 type --delay 40 '$USER_PASS'" >/dev/null 2>&1; sleep 2
shot 15-cal-users-filled
calkey alt+n 3; shot 16-cal-summary
calkey alt+i 3; shot 17-cal-confirm
calkey alt+i 10; shot 18-cal-installing
done_ok() { vssh "sudo grep -qE 'Installation complete|ViewModule \"finished@finished\"|Starting job \"umount\"' /root/.cache/calamares/session.log /tmp/calamares.log 2>/dev/null"; }
if wait_for 1500 done_ok; then
  sleep 20; shot 19-cal-finished; pass "Calamares installs Gooseberry OS on the empty disk"
else
  shot 19-cal-stuck; fail "Calamares installs Gooseberry OS on the empty disk" "see calamares.log"
fi
vssh "sudo cat /root/.cache/calamares/session.log 2>/dev/null || cat /tmp/calamares.log" > "$OUT/calamares.log" 2>&1
check "the installed disk holds a root file system" vssh "sudo lsblk -no FSTYPE /dev/vda | grep -q ext4"
cleanup; sleep 3

# ---------- 3. the installed system ----------
log "Booting the installed system"
vm disk
sleep 40
for i in $(seq 30); do shot 20-installed-greeter >/dev/null 2>&1; lively 20-installed-greeter && break; sleep 5; done
sleep 10; shot 20-installed-greeter
check "installed system boots to the login screen" lively 20-installed-greeter
qmp type "$USER_PASS\n" >/dev/null; sleep 40
shot 21-installed-welcome
check "login of the user made by the installer opens the desktop (Welcome on top)" lively 21-installed-welcome
cleanup
finish
