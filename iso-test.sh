#!/bin/bash
# Test of the Gooseberry OS ISO in a throwaway KVM virtual machine:
#   1. boot the ISO (live session, automatic login), check the desktop;
#   2. install it on the empty virtual disk with Calamares, driven by
#      xdotool through a temporary ssh access to the live system;
#   3. boot the installed system and run all the desktop checks of run.sh
#      on it (INSTALLED mode); the installed disk is kept in
#      $WORK/installed, so STAGE=installed repeats only this step.
# Nothing is changed on the host. Screenshots and report in
# $WORK/iso-results-STAMP (index.html opened at the end, as run.sh does).
#
# Usage: ./iso-test.sh [path/to/gooseberry-os.iso]
#   (default: the newest ../gooseberry-live/dist/*.iso)
#
# Environment: WORK, MEM=3072, CPUS=2, UEFI=1 (OVMF instead of BIOS),
#   SECBOOT=1 (UEFI with Secure Boot on and Microsoft's keys enrolled),
#   DUALBOOT=1 (UEFI; the disk first gets a Windows-like layout: ESP with
#   EFI/Microsoft/Boot/bootmgfw.efi, MSR, NTFS; Calamares installs
#   alongside; Windows' files and boot entry must survive),
#   CRYPT=1 (tick "Encrypt system" in the installer; the installed
#   system's boot then asks for the passphrase),
#   GUI=1 (watch the VM), KEEP=1, SHOW=0 (no browser at the end),
#   STAGE=installed (only step 3, on the disk of the last full run),
#   PUBLISH=0 (do not write the website test results page; SITE=dir of the site)
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ISO="${1:-$(ls -t "$(dirname "$HERE")"/gooseberry-live/dist/*.iso 2>/dev/null | head -1)}"
[ -f "$ISO" ] || { echo "No ISO (give its path)"; exit 2; }
WORK="${WORK:-/var/tmp/gooseberry-vm}"
MEM="${MEM:-3072}"; CPUS="${CPUS:-2}"
USER_NAME=gooseberry; USER_PASS=TourBerry26; LIVE_USER=gooseberry
LUKS_PASS=BerryVault26
[ "${SECBOOT:-0}" = 1 ] && UEFI=1
[ "${DUALBOOT:-0}" = 1 ] && UEFI=1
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
PROXY_PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
HTTP_PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
SSH_OPTS=(-i "$KEY" -p "$SSH_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5)
vssh() { ssh "${SSH_OPTS[@]}" "$LIVE_USER@127.0.0.1" "$@"; }
SESSION_ENV='p=$(pgrep -u $(id -u) -nx cocon-panel);
  while IFS= read -r -d "" v; do case "$v" in DISPLAY=*|XAUTHORITY=*|DBUS_SESSION_BUS_ADDRESS=*|XDG_*|PATH=*) export "$v";; esac; done < /proc/$p/environ;'
vx() { vssh "$SESSION_ENV $*"; }
# the login screen or desktop: the blurred wallpaper in the lower left
# (a text console or firmware screen is flat black there)
on_wallpaper() { python3 - "$OUT/$1.png" <<'PY'
import sys
from PIL import Image, ImageStat
im = Image.open(sys.argv[1]).convert('L')
w, h = im.size
st = ImageStat.Stat(im.crop((0, int(h * 0.5), int(w * 0.3), int(h * 0.85))))
sys.exit(0 if st.stddev[0] > 3 and st.mean[0] > 12 else 1)
PY
}
# a screenshot shows a picture or a desktop, not a flat colour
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
  [ -n "$QEMU_PID" ] && [ "${KEEP:-0}" != 1 ] && { qmp quit >/dev/null 2>&1 || kill "$QEMU_PID" 2>/dev/null; }
  QEMU_PID=""
}
trap 'cleanup; exit 130' INT TERM
finish() {
  [ "${KEEP:-0}" != 1 ] && rm -f "$RUN/disk.qcow2"
  echo >> "$REPORT"; echo "Result: $PASSED passed, $FAILED failed" | tee -a "$REPORT"
  python3 "$HERE/gallery.py" "$OUT" >/dev/null 2>&1 && echo "Screenshots: $OUT/index.html"
  # the website's test results page (committing and pushing it is a
  # separate step); PUBLISH=0 skips it
  SITE="${SITE:-$HERE/../gooseberryos.github.io}"
  if [ "${PUBLISH:-1}" = 1 ] && [ -f "$SITE/index.html" ]; then
    python3 "$HERE/publish-results.py" "$OUT" "$SITE" && echo "Website page: $SITE/test-results.html"
  fi
  [ "${SHOW:-1}" = 1 ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && xdg-open "$OUT/index.html" >/dev/null 2>&1 &
  [ "$FAILED" = 0 ]
}

# the full desktop checks of run.sh on the installed disk (an overlay:
# the saved disk stays as it is); their results count here too
installed_checks() {
  log "Checking the installed system (run.sh --desktop on $WORK/installed)"
  INSTALLED="$WORK/installed" SHOW=0 UEFI="${UEFI:-0}" SECBOOT="${SECBOOT:-0}" GUI_RES=1280x800 FULLSCREEN=0 "$HERE/run.sh" --desktop > "$OUT/installed-run.out" 2>&1
  local res dir
  res=$(sed -n 's/^Passed: \([0-9]*\) *Failed: \([0-9]*\).*/\1 \2/p' "$OUT/installed-run.out" | tail -1)
  dir=$(sed -n 's/^Results: //p' "$OUT/installed-run.out" | tail -1)
  grep -E '^FAIL' "$OUT/installed-run.out" | sed 's/^FAIL  /FAIL  installed system: /' | tee -a "$REPORT"
  if [ -n "$res" ]; then
    PASSED=$((PASSED + ${res% *})); FAILED=$((FAILED + ${res#* }))
    echo "Installed system: ${res% *} passed, ${res#* } failed (${dir:-see installed-run.out})" | tee -a "$REPORT"
  else fail "installed system checks ran to the end" "see installed-run.out"; fi
  [ -n "$dir" ] && ln -sfn "$dir" "$OUT/installed-results"
}

ISO_ID=$(cut -d' ' -f1 "$ISO.sha256" 2>/dev/null || stat -c %s-%Y "$ISO")
echo "Gooseberry OS ISO test $STAMP" > "$REPORT"
echo "ISO: $(basename "$ISO") ($(du -h "$ISO" | cut -f1))" >> "$REPORT"
FW=BIOS; [ "${UEFI:-0}" = 1 ] && FW=UEFI; [ "${SECBOOT:-0}" = 1 ] && FW="UEFI, Secure Boot"
[ "${CRYPT:-0}" = 1 ] && FW="$FW, encrypted install"
echo "VM: $MEM MiB, $CPUS CPUs, $FW" >> "$REPORT"; echo >> "$REPORT"
size=$(stat -c %s "$ISO")
if [ "$size" -lt $((2200 * 1024 * 1024)) ]; then pass "ISO size under 2.2 GB" "$((size / 1048576)) MiB"
else fail "ISO size under 2.2 GB" "$((size / 1048576)) MiB"; fi
if [ -f "$ISO.sha256" ]; then check "ISO checksum file matches" bash -c "cd '$(dirname "$ISO")' && sha256sum -c '$(basename "$ISO").sha256'"; fi

ssh-keygen -q -t ed25519 -N '' -f "$KEY"
cp "$KEY.pub" "$RUN/www/key.pub"
# typed at a text console of the live system: ssh for the test, as root.
# apt goes through the host's caching proxy, given on the command line
# only: no proxy setting may end up in the system Calamares copies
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

qemu-img create -q -f qcow2 "$RUN/disk.qcow2" 24G
FW_OPT=()
if [ "${SECBOOT:-0}" = 1 ]; then
  # Secure Boot: the SMM build of OVMF with Microsoft's keys, as on a PC
  cp /usr/share/OVMF/OVMF_VARS_4M.ms.fd "$RUN/ovmf-vars.fd" || { echo "OVMF missing"; exit 2; }
  FW_OPT=(-machine q35,smm=on -global driver=cfi.pflash01,property=secure,value=on
          -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd
          -drive if=pflash,format=raw,file="$RUN/ovmf-vars.fd")
elif [ "${UEFI:-0}" = 1 ]; then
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

# STAGE=installed: only the checks of the installed system, on the disk
# kept by the last full run (no ISO boot, no installation)
if [ "${STAGE:-}" = installed ]; then
  [ -f "$WORK/installed/env" ] || { echo "No installed disk yet: run without STAGE first"; exit 2; }
  grep -qx "ISO_ID=$ISO_ID" "$WORK/installed/env" || log "note: the installed disk comes from another ISO ($(sed -n 's/^ISO=//p' "$WORK/installed/env"))"
  installed_checks; finish; exit
fi

# ---------- 1. live session ----------
log "Booting the ISO"
vm cdrom
# the menu is up for its 10 s countdown only: take the picture as soon as
# the logo is drawn (up to 20 s), not after a fixed wait
for _ in $(seq 20); do
  sleep 1
  qmp screendump "$OUT/00-iso-boot-menu.png" >/dev/null 2>&1 || continue
  python3 -c "
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert('RGB'); w, h = im.size
box = im.crop((w // 2 - 80, 0, w // 2 + 80, h // 3))
sys.exit(0 if sum(1 for r, g, b in box.getdata() if g > 150 and g > r + 30 and g > b + 30) > 400 else 1)" "$OUT/00-iso-boot-menu.png" 2>/dev/null && break
done
log "screenshot 00-iso-boot-menu.png"
# the boot menu (GRUB, BIOS and UEFI alike): the Gooseberry theme at
# 1024x768 or more (sharp text), the green logo in the top part
check "boot menu shows the Gooseberry GRUB theme" python3 - "$OUT/00-iso-boot-menu.png" <<'PY2'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert('RGB')
w, h = im.size
if w < 1024:
    print('size', im.size); sys.exit(1)
box = im.crop((w // 2 - 80, 0, w // 2 + 80, h // 3))
green = sum(1 for r, g, b in box.getdata() if g > 150 and g > r + 30 and g > b + 30)
print('size', im.size, 'green logo pixels', green)
sys.exit(0 if green > 400 else 1)
PY2
# the entries' text stays put when the selection moves (normal entries have
# a box as wide as the highlight's; before 0.6.1 the selected text moved
# 8 px right and down). Down stops the countdown; Up comes back.
qmp key down >/dev/null 2>&1; sleep 1.5
qmp screendump "$OUT/00b-iso-boot-menu-down.png" >/dev/null 2>&1
qmp key up >/dev/null 2>&1; sleep 1
check "boot menu text does not move when the selection moves" python3 - "$OUT/00-iso-boot-menu.png" "$OUT/00b-iso-boot-menu-down.png" <<'PY2'
import sys
from PIL import Image
def lines(path):
    im = Image.open(path).convert('RGB'); w, h = im.size
    x0, x1 = w // 2 - 320, w // 2 + 320
    y0, y1 = int(h * 0.22) + 104, int(h * 0.22) + 104 + int(h * 0.36)
    px = im.load(); rows = []
    for y in range(y0, y1):
        xs = [x for x in range(x0, x1) if min(px[x, y]) > 170]
        rows.append((y, min(xs)) if xs else None)
    out, cur = [], None
    for r in rows + [None]:            # bands of rows with text: (top, left)
        if r and cur is None: cur = [r[0], r[1]]
        elif r: cur[1] = min(cur[1], r[1])
        elif cur: out.append(tuple(cur)); cur = None
    return out
a, b = lines(sys.argv[1]), lines(sys.argv[2])
print('entry 1 selected', a[:3], '/ entry 2 selected', b[:3])
ok = len(a) >= 2 and len(a) == len(b) and all(abs(p - q) <= 1 for s, t in zip(a, b) for p, q in zip(s, t))
sys.exit(0 if ok else 1)
PY2
qmp key ret >/dev/null 2>&1      # the first menu entry, without waiting
sleep 60
for i in $(seq 40); do shot 01-live-desktop >/dev/null 2>&1; lively 01-live-desktop && break; sleep 5; done
sleep 25; shot 01-live-desktop
check "live boot reaches the screen" lively 01-live-desktop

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

check "live session: $LIVE_USER logged in automatically by cocon-dm" \
  vssh "loginctl list-sessions --no-legend | grep -q ' $LIVE_USER .*seat0' && pgrep -u $LIVE_USER -x cocon-panel"
for p in cocon-session cocon-panel cocon-dock picom; do check "$p running in the live session" vssh "pgrep -u $LIVE_USER -x $p"; done
check "Gooseberry packages installed" vssh "dpkg -s gooseberry-desktop gooseberry-welcome cocon | grep -c '^Status: install ok installed' | grep -qx 3"
check "the installer is on the live dock" vssh "head -1 ~/.config/cocon/favorites | grep -qx calamares-install-debian.desktop"
check "the installer launcher is named Install Gooseberry OS" \
  vssh "grep -qx 'Name=Install Gooseberry OS' /usr/share/gooseberry/applications/calamares-install-debian.desktop"
B=/etc/calamares/branding/gooseberry
check "installer: this release's version, Gooseberry stylesheet, hostname from the first name" \
  vssh "! grep -q '@VERSION@' $B/branding.desc && grep -q 'versionedName: *Gooseberry OS [0-9]' $B/branding.desc && test -s $B/stylesheet.qss && grep -qF 'first}-gooseberry' /etc/calamares/modules/users.conf"
check "no build-time apt proxy left in the image" vssh "! grep -rqis 'proxy' /etc/apt/apt.conf /etc/apt/apt.conf.d/"
check "no floppy driver in the image" vssh '! ls /usr/lib/modules/*/kernel/drivers/block/floppy.ko* 2>/dev/null | grep -q .'
check "Plymouth theme is gooseberry" vssh "[ \"\$(/usr/sbin/plymouth-set-default-theme)\" = gooseberry ]"
# live-build writes /etc/os-release at bootstrap from Debian's file; the
# image hook writes it again from Gooseberry's (IMAGE_ID=live kept)
check "live session says Gooseberry OS (os-release, hostnamectl)" \
  vssh "grep -qx ID=gooseberry /etc/os-release && grep -qx IMAGE_ID=live /etc/os-release && hostnamectl | grep -q 'Operating System: Gooseberry OS'"
if [ "${SECBOOT:-0}" = 1 ]; then
  check "live system booted with Secure Boot on" \
    vssh "sudo dmesg | grep -qi 'secure boot enabled'"
fi
check "PipeWire sound in the live session" vx "pactl info | grep -q 'on PipeWire'"
check "NetworkManager is online" vssh "nmcli -t -f STATE general | grep -qx connected"
USED=$(vssh "awk '/^MemTotal:/{t=\$2} /^MemAvailable:/{a=\$2} END{print int((t-a)/1024)}' /proc/meminfo")
vssh "free -m; ps -eo rss,comm --sort=-rss | head -25" > "$OUT/memory-live.txt" 2>&1
log "live session memory used: $USED MiB"
vx "pkill -f '^/usr/bin/python3 /usr/bin/gooseberry-welcome'" >/dev/null 2>&1; sleep 2
shot 03-live-desktop-clean

# ---------- 2. install with Calamares ----------
PART_CHOICE=erase
if [ "${DUALBOOT:-0}" = 1 ]; then
  # a disk as a PC with Windows has it (made from the live system)
  log "Windows-like disk layout (DUALBOOT=1)"
  vssh "sudo sh -s" >>"$OUT/run.log" 2>&1 <<'WIN'
set -e
sfdisk -q /dev/vda <<PT
label: gpt
size=300MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI system partition"
size=16MiB, type=E3C9E316-0B5C-4DB8-817D-F92DF00215AE, name="Microsoft reserved partition"
type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="Basic data partition"
PT
udevadm settle
mkfs.vfat -F 32 -n SYSTEM /dev/vda1
mkfs.ntfs -Q -L Windows /dev/vda3
mkdir -p /mnt/esp && mount /dev/vda1 /mnt/esp
mkdir -p /mnt/esp/EFI/Microsoft/Boot /mnt/esp/EFI/Boot
printf 'MZ fake Windows Boot Manager\n' > /mnt/esp/EFI/Microsoft/Boot/bootmgfw.efi
cp /mnt/esp/EFI/Microsoft/Boot/bootmgfw.efi /mnt/esp/EFI/Boot/bootx64.efi
echo bcd > /mnt/esp/EFI/Microsoft/Boot/BCD
umount /mnt/esp
mkdir -p /mnt/win && mount -t ntfs3 /dev/vda3 /mnt/win 2>/dev/null || mount -t ntfs-3g /dev/vda3 /mnt/win
mkdir -p /mnt/win/Windows/System32 && echo keep > /mnt/win/Windows/System32/gooseberry-test.txt
umount /mnt/win
WIN
  check "the Windows-like disk is ready (ESP, MSR, NTFS)" vssh "lsblk -no FSTYPE /dev/vda | tr '\n' ' ' | grep -q 'vfat.*ntfs'"
  check "the live system can shrink NTFS for an install alongside (ntfsresize)" vssh "command -v ntfsresize || test -x /usr/sbin/ntfsresize"
  PART_CHOICE=alongside
fi
log "Installing with Calamares"
# test-only answers: erase the disk, the user's names (Calamares presets)
vssh "sudo sh -c 'cat > /etc/calamares/modules/partition.conf'" <<EOF
---
efiSystemPartition: "/boot/efi"
initialPartitioningChoice: $PART_CHOICE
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
CALWIN="xdotool search --onlyvisible --name 'Gooseberry OS Installer'"
cal_win() { vx "$CALWIN | head -1" | grep -q .; }
if wait_for 60 cal_win; then pass "Calamares opens"; else fail "Calamares opens"; fi
if [ "${STOP_AT:-}" = calamares ]; then
  log "stopped at Calamares: ssh ${SSH_OPTS[*]} $LIVE_USER@127.0.0.1"
  kill "$HTTP_PID" 2>/dev/null; exit 0
fi
sleep 5; shot 10-cal-welcome
calkey() { vx "$CALWIN windowactivate; sleep 0.5; xdotool key --clearmodifiers $1" >/dev/null 2>&1; sleep "${2:-3}"; }
calkey alt+n; shot 11-cal-location
calkey alt+n; shot 12-cal-keyboard
calkey alt+n 5; shot 13-cal-partition
if [ "${DUALBOOT:-0}" = 1 ]; then
  # "Install alongside" waits for the partition to shrink: a click on the
  # NTFS partition (the long bar in "Current"); the split comes preset
  vx "$CALWIN windowactivate; sleep 0.5; xdotool mousemove 780 583 click 1" >/dev/null 2>&1; sleep 3
  shot 13c-cal-alongside
fi
if [ "${CRYPT:-0}" = 1 ]; then
  # "Encrypt system" (Alt+R), then the passphrase twice in the fields
  # that appear beside it
  # A click on the box (keys tick it on the BIOS page only); the row is
  # lower on the UEFI page (no boot loader location row), so both places
  # are tried until the passphrase fields (white boxes) show
  fields() { python3 - "$OUT/13a-cal-encrypt-box.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert('RGB')
rows = sum(1 for y in range(470, 600)
           if sum(1 for x in range(470, 680) if im.getpixel((x, y)) == (255, 255, 255)) > 180)
sys.exit(0 if rows >= 12 else 1)
PY
  }
  for yy in 512 550; do
    vx "$CALWIN windowactivate; sleep 0.5; xdotool mousemove 338 $yy click 1" >/dev/null 2>&1; sleep 2
    qmp screendump "$OUT/13a-cal-encrypt-box.png" >/dev/null 2>&1
    fields && break
  done
  vx "$CALWIN windowactivate; sleep 0.5; xdotool key Tab sleep 0.3 type --delay 40 '$LUKS_PASS'; xdotool key Tab sleep 0.3 type --delay 40 '$LUKS_PASS'" >/dev/null 2>&1; sleep 2
  shot 13b-cal-encrypt
fi
calkey alt+n 3; shot 14-cal-users
# users page: full name, login and computer name come preset; the focus
# starts in the full name field: three Tabs reach the first password field
vx "$CALWIN windowactivate; sleep 0.5; xdotool key Tab Tab Tab sleep 0.3 type --delay 40 '$USER_PASS'; xdotool key Tab sleep 0.3 type --delay 40 '$USER_PASS'" >/dev/null 2>&1; sleep 2
shot 15-cal-users-filled
calkey alt+n 3; shot 16-cal-summary
calkey alt+i 3; shot 17-cal-confirm
calkey alt+i 10; shot 18-cal-installing
# the slideshow shows pictures while installing, not an empty page
check "installer slideshow shows the slides" python3 -c "
import sys
from PIL import Image, ImageStat
im = Image.open('$OUT/18-cal-installing.png').convert('L')
w, h = im.size
sys.exit(ImageStat.Stat(im.crop((int(w * .35), int(h * .25), int(w * .85), int(h * .7)))).stddev[0] < 12)"
# Fail fast: the jobs start within two minutes of Install (else a page
# was not filled in), then the log grows until the last job; a log quiet
# for ten minutes means the installer hangs.
started() { vssh "grep -q 'Starting job' /tmp/calamares.log"; }
done_ok() { vssh "grep -qiE 'Starting job.*(unmount|umount)|installation (is )?complete|onInstallationDone' /tmp/calamares.log"; }
INSTALL_OK=0
if wait_for 120 started; then
  pass "Calamares starts installing"
  last_size=0; quiet_since=$SECONDS
  # an error dialog of Calamares ends the wait at once
  cal_failed() { vssh "grep -qiE 'Installation failed' /tmp/calamares.log"; }
  while ! done_ok && ! cal_failed; do
    size=$(vssh "stat -c %s /tmp/calamares.log" 2>/dev/null || echo 0)
    if [ "$size" != "$last_size" ]; then last_size=$size; quiet_since=$SECONDS
    elif [ $((SECONDS - quiet_since)) -ge 600 ]; then break; fi
    sleep 10
  done
  if done_ok; then INSTALL_OK=1; sleep 20; shot 19-cal-finished
    pass "Calamares installs Gooseberry OS on the empty disk"
  elif cal_failed; then shot 19-cal-failed
    fail "Calamares installs Gooseberry OS on the empty disk" "$(vssh "grep -iE -m1 -A2 'Installation failed' /tmp/calamares.log" | tr -s ' \n' ' ' | cut -c1-200)"
  else shot 19-cal-stuck; fail "Calamares installs Gooseberry OS on the empty disk" "no progress for 10 min, see calamares.log"; fi
else
  shot 19-cal-not-started; fail "Calamares starts installing" "no job two minutes after Install: see 15-cal-users-filled.png"
fi
vssh "sudo cat /root/.cache/calamares/session.log 2>/dev/null || cat /tmp/calamares.log" > "$OUT/calamares.log" 2>&1
if [ "$INSTALL_OK" != 1 ]; then cleanup; finish; exit; fi
sleep 20
CRYPT_OK=0
if [ "${CRYPT:-0}" = 1 ]; then
  if vssh "sudo lsblk -no FSTYPE /dev/vda | grep -q crypto_LUKS"; then CRYPT_OK=1; pass "the installed root file system is encrypted (LUKS)"
  else fail "the installed root file system is encrypted (LUKS)"; shot 19b-not-encrypted; fi
fi
if [ "$CRYPT_OK" = 1 ]; then
  # Calamares leaves its mapping open: use it, else open the volume
  ROOTDEV=$(vssh "lsblk -lnpo NAME,TYPE /dev/vda | awk '\$2==\"crypt\"{print \$1; exit}'")
  OPENED=0
  if [ -z "$ROOTDEV" ]; then
    vssh "printf %s '$LUKS_PASS' | sudo cryptsetup open --key-file=- \$(lsblk -lnpo NAME,FSTYPE /dev/vda | awk '\$2==\"crypto_LUKS\"{print \$1; exit}') gbtest" >>"$OUT/run.log" 2>&1
    ROOTDEV=/dev/mapper/gbtest; OPENED=1
  fi
  log "encrypted root: $ROOTDEV"
  check "the encrypted disk holds an ext4 root file system" vssh "sudo lsblk -no FSTYPE $ROOTDEV | grep -q ext4"
  check "installed: the initramfs unlocks the root with a key file (one passphrase at boot)" \
    vssh "sudo mount $ROOTDEV /mnt 2>/dev/null; f=\$(ls /mnt/boot/initrd.img-* | head -1); sudo lsinitramfs \$f | grep -q 'crypto_keyfile.bin'; r=\$?; sudo umount /mnt; exit \$r"
else
  check "the installed disk holds a root file system" vssh "sudo lsblk -no FSTYPE /dev/vda | grep -q ext4"
  ROOTDEV="\$(lsblk -lnpo NAME,FSTYPE /dev/vda | awk '\$2==\"ext4\"{print \$1; exit}')"
fi
# the new system, looked at from the live one
vssh "sudo mkdir -p /mnt/t && sudo mount $ROOTDEV /mnt/t" >>"$OUT/run.log" 2>&1
check "installed: no automatic login left from the live system" vssh "grep -qx 'autologin-user=' /mnt/t/etc/cocon/dm.conf"
check "installed: user $USER_NAME in sudo and netdev" vssh "grep -q '^sudo:.*$USER_NAME' /mnt/t/etc/group && grep -q '^netdev:.*$USER_NAME' /mnt/t/etc/group"
if [ "${DUALBOOT:-0}" = 1 ]; then
  check "dual boot: the Windows partition is still NTFS with its files" \
    vssh "sudo mkdir -p /mnt/win && sudo mount -o ro \$(lsblk -lnpo NAME,FSTYPE /dev/vda | awk '\$2==\"ntfs\"{print \$1; exit}') /mnt/win && test -f /mnt/win/Windows/System32/gooseberry-test.txt; r=\$?; sudo umount /mnt/win; exit \$r"
  check "dual boot: the ESP was kept (Windows Boot Manager still there, GRUB added)" \
    vssh "sudo mkdir -p /mnt/esp && sudo mount -o ro /dev/vda1 /mnt/esp && test -f /mnt/esp/EFI/Microsoft/Boot/bootmgfw.efi && test -f /mnt/esp/EFI/Microsoft/Boot/BCD && ls /mnt/esp/EFI | grep -qiv -e microsoft -e '^boot\$'; r=\$?; ls -R /mnt/esp/EFI; sudo umount /mnt/esp; exit \$r"
  check "dual boot: the GRUB menu has a Windows entry (os-prober)" \
    vssh "sudo grep -q \"menuentry 'Windows Boot Manager\" /mnt/t/boot/grub/grub.cfg"
fi
check "installed: live-boot and Calamares removed" vssh "! ls /mnt/t/usr/bin/calamares /mnt/t/usr/lib/live/boot >/dev/null 2>&1"
check "installed: cocon-dm is the display manager" vssh "[ \"\$(readlink -f /mnt/t/etc/systemd/system/display-manager.service)\" = /usr/lib/systemd/system/cocon-dm.service ] || [ \"\$(readlink /mnt/t/etc/systemd/system/display-manager.service)\" = /usr/lib/systemd/system/cocon-dm.service ]"
check "installed: no apt proxy setting" vssh "! grep -rqis proxy /mnt/t/etc/apt/apt.conf /mnt/t/etc/apt/apt.conf.d/"

# Test access to the installed system, added from the live one (test VM
# only): ssh with the test key and the tools the desktop checks use.
# Services are kept from starting in the chroot (policy-rc.d).
log "Adding ssh and the test tools to the installed system"
cp "$KEY.pub" "$RUN/www/key.pub"
cat > "$RUN/www/inject" <<EOF
#!/bin/sh
set -e
T=/mnt/t
for d in dev dev/pts proc sys run; do mount --bind /\$d \$T/\$d; done
cp \$T/etc/resolv.conf /tmp/resolv.installed 2>/dev/null || :
cp -L /etc/resolv.conf \$T/etc/resolv.conf
printf '#!/bin/sh\nexit 101\n' > \$T/usr/sbin/policy-rc.d; chmod +x \$T/usr/sbin/policy-rc.d
P="-o Acquire::http::Proxy=http://10.0.2.2:$PROXY_PORT -o Acquire::https::Proxy=DIRECT"
export DEBIAN_FRONTEND=noninteractive
chroot \$T apt-get \$P update -q
chroot \$T apt-get \$P install -y -q --no-install-recommends openssh-server xdotool wmctrl x11-utils \
  x11-xserver-utils xdg-utils libglib2.0-bin python3-evdev python3-gi gir1.2-gtk-3.0 xinput dbus-bin \
  hostapd dnsmasq-base
rm -f \$T/usr/sbin/policy-rc.d
chroot \$T systemctl enable ssh
uid=\$(awk -F: '\$1=="$USER_NAME"{print \$3}' \$T/etc/passwd)
install -d -m 700 -o \$uid -g \$uid \$T/home/$USER_NAME/.ssh
curl -fsS http://10.0.2.2:$HTTP_PORT/key.pub > \$T/home/$USER_NAME/.ssh/authorized_keys
chown \$uid:\$uid \$T/home/$USER_NAME/.ssh/authorized_keys
if [ -e /tmp/resolv.installed ]; then cp /tmp/resolv.installed \$T/etc/resolv.conf; else rm -f \$T/etc/resolv.conf; fi
for d in run sys proc dev/pts dev; do umount \$T/\$d; done
EOF
if vssh "curl -fsS http://10.0.2.2:$HTTP_PORT/inject | sudo sh" >"$OUT/inject.log" 2>&1; then
  pass "test access added to the installed system"
else fail "test access added to the installed system" "see inject.log"; fi
vssh "sudo umount /mnt/t; sync" >/dev/null 2>&1
[ "${OPENED:-0}" = 1 ] && vssh "sudo cryptsetup close gbtest" >/dev/null 2>&1
vssh "sudo systemctl poweroff" >/dev/null 2>&1
wait_for 60 eval '! kill -0 $QEMU_PID'
cleanup; sleep 2

# the installed disk is kept for STAGE=installed runs (one at a time)
INST="$WORK/installed"
rm -rf "${INST:?}"; mkdir -p "$INST"
mv "$RUN/disk.qcow2" "$INST/disk.qcow2"
cp "$KEY" "$INST/id_ed25519"
[ -f "$RUN/ovmf-vars.fd" ] && cp "$RUN/ovmf-vars.fd" "$INST/ovmf-vars.fd"
printf 'USER_NAME=%s\nUSER_PASS=%s\nISO=%s\nISO_ID=%s\n' "$USER_NAME" "$USER_PASS" "$(basename "$ISO")" "$ISO_ID" > "$INST/env"
[ "${CRYPT_OK:-0}" = 1 ] && echo "LUKS_PASS=$LUKS_PASS" >> "$INST/env"
[ "${SECBOOT:-0}" = 1 ] && echo "SECBOOT=1" >> "$INST/env"
installed_checks
finish
