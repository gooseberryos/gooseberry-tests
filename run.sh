#!/bin/bash
# Automated test of the Cocon Debian package in a throwaway KVM virtual
# machine: download the Debian 13 cloud image, boot a fresh copy, install
# the .deb, make cocon-dm the display manager, log in through the real
# greeter and check the desktop. Nothing is changed on the host.
#
# Usage: ./run.sh [--desktop] [path/to/cocon_*.deb]
#
#   --desktop   also install the Gooseberry packages (newest
#               ../gooseberry-desktop/dist/*.deb) and run the Gooseberry
#               desktop checks (desktop-checks.sh) in a 2 GB VM
#
# Environment:
#   WORK=/var/tmp/gooseberry-vm   image cache, VM disk and results
#   BROWSER=firefox-esr      browser installed in the VM ("" for none;
#                            default none with --desktop: GNOME Web comes with it)
#   GUI=1                    show the VM screen in a window while it runs
#   FULLSCREEN=0             with GUI=1: a normal window, not full screen
#                            (Ctrl+Alt+F toggles full screen in the window)
#   TOUCHPAD=host            with GUI=1: the laptop touchpad goes to the VM
#                            (gestures reach the guest; see below)
#   UEFI=1                   boot with UEFI firmware (OVMF) instead of BIOS,
#                            the path of most laptops (efifb, simpledrm)
#   KEEP=1                   leave the VM running at the end (ssh line printed)
#   MANUAL=1                 stop at the login screen and leave the VM for a
#                            person to try (see try.sh, which sets this)
#   TRY_ENV=FILE             with MANUAL=1: where to write the VM details
#                            (default $WORK/try.env, read by try.sh)
#   MEM=3072 CPUS=2          VM size (MEM=2048 with --desktop)
#   MEM_BUDGET=700           --desktop: MiB used after login, at most
#   APT_REPO=URL             install cocon (and with --desktop the Gooseberry
#                            packages) from this apt repository, as a user
#                            would, instead of the local .debs; for example
#                            https://gooseberryos.org/apt
#   APT_KEY=URL              its signing key (default URL/gooseberry-archive-keyring.asc)
#   SECBOOT=1                UEFI with Secure Boot (Microsoft keys), as on a PC
#   INSTALLED=DIR            test a system installed from the ISO instead
#                            (implies --desktop): DIR holds disk.qcow2, the
#                            ssh key and env, as iso-test.sh leaves them in
#                            $WORK/installed; booted through an overlay, so
#                            the disk stays as it is. No packages installed.
#   BASE_CACHE=0             do not use (or make) the prepared base image:
#                            the cloud image with X, the test tools and the
#                            dependencies already installed, kept as
#                            $WORK/base-KEY.qcow2 for a week; saves the
#                            package installation of later runs
#
# Needs: qemu-system-x86_64, qemu-img, /dev/kvm access, python3, ssh,
# ImageMagick (convert) for the screenshot crops. No root.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")/cocon"
DESKTOP=0
if [ "${1:-}" = --desktop ]; then DESKTOP=1; shift; fi
INSTALLED="${INSTALLED:-}"
if [ -n "$INSTALLED" ]; then
  [ -f "$INSTALLED/env" ] && [ -f "$INSTALLED/disk.qcow2" ] ||
    { echo "INSTALLED=$INSTALLED: no disk.qcow2 and env (made by iso-test.sh)"; exit 2; }
  DESKTOP=1
fi
DEB="${1:-$(ls -t "$ROOT"/dist/cocon_*_amd64.deb 2>/dev/null | head -1)}"
WORK="${WORK:-/var/tmp/gooseberry-vm}"
# gooseberry-desktop brings its own browser (GNOME Web)
if [ "$DESKTOP" = 1 ]; then BROWSER="${BROWSER-}"; else BROWSER="${BROWSER-firefox-esr}"; fi
if [ "$DESKTOP" = 1 ]; then MEM="${MEM:-2048}"; else MEM="${MEM:-3072}"; fi
MEM_BUDGET="${MEM_BUDGET:-700}"
GB_DEBS=()
if [ "$DESKTOP" = 1 ]; then
  GB_DIST="$(dirname "$HERE")/gooseberry-desktop/dist"
  GB_VER="$(ls -t "$GB_DIST"/gooseberry-settings_*_all.deb 2>/dev/null | head -1 | sed 's/.*gooseberry-settings_\(.*\)_all.deb/\1/')"
  for p in gooseberry-desktop gooseberry-base gooseberry-archive-keyring gooseberry-settings gooseberry-theme gooseberry-boot gooseberry-welcome; do
    GB_DEBS+=("$GB_DIST/${p}_${GB_VER}_all.deb")
  done
  # Gooseberry's Openbox (gooseberry-desktop/openbox/build.sh)
  OB_DIST="$(dirname "$HERE")/gooseberry-desktop/openbox/dist"
  OB_VER="$(ls -t "$OB_DIST"/openbox_*_amd64.deb 2>/dev/null | head -1 | sed 's/.*openbox_\(.*\)_amd64.deb/\1/')"
  for p in openbox libobrender32v5 libobt2v5; do
    GB_DEBS+=("$OB_DIST/${p}_${OB_VER}_amd64.deb")
  done
fi
CPUS="${CPUS:-2}"
IMG_URL="https://cloud.debian.org/images/cloud/trixie/latest"
IMG_NAME="debian-13-generic-amd64.qcow2"
USER_NAME=gooseberry
USER_PASS=tour

if [ -n "${APT_REPO:-}" ]; then
  # an address that redirects (gooseberryos.github.io -> gooseberryos.org):
  # use where it leads, the address apt reports and the checks look for. One
  # that only the VM can reach (10.0.2.2) stays as given
  r="$(curl -fsSL -m 15 -o /dev/null -w '%{url_effective}' "$APT_REPO/dists/trixie/InRelease" 2>/dev/null)" &&
    APT_REPO="${r%/dists/trixie/InRelease}"
  APT_KEY="${APT_KEY:-$APT_REPO/gooseberry-archive-keyring.asc}"
  DEB="$APT_REPO"; GB_DEBS=()
fi
if [ -n "$INSTALLED" ]; then
  USER_NAME="$(sed -n 's/^USER_NAME=//p' "$INSTALLED/env")"
  USER_PASS="$(sed -n 's/^USER_PASS=//p' "$INSTALLED/env")"
  LUKS_PASS="$(sed -n 's/^LUKS_PASS=//p' "$INSTALLED/env")"
  grep -qx SECBOOT=1 "$INSTALLED/env" && SECBOOT=1
else
  [ -n "${APT_REPO:-}" ] || [ -f "$DEB" ] || { echo "No .deb found (give its path)"; exit 2; }
  for f in "${GB_DEBS[@]}"; do [ -f "$f" ] || { echo "Missing: $f (run ../gooseberry-desktop/build.sh)"; exit 2; }; done
fi
for t in qemu-system-x86_64 qemu-img python3 ssh scp curl convert; do
  command -v "$t" >/dev/null || { echo "Missing: $t"; exit 2; }
done
[ -r /dev/kvm ] && [ -w /dev/kvm ] || { echo "No access to /dev/kvm"; exit 2; }

STAMP="$(date +%Y%m%d-%H%M%S)"
RUN="$WORK/run-$STAMP"
OUT="$WORK/results-$STAMP"
mkdir -p "$WORK" "$RUN" "$OUT" "$RUN/seed"
REPORT="$OUT/report.txt"
QMP_SOCK="$RUN/qmp.sock"
KEY="$RUN/id_ed25519"
PASSED=0; FAILED=0

log()  { echo "[$(date +%T)] $*" | tee -a "$OUT/run.log"; }
pass() { PASSED=$((PASSED+1)); echo "PASS  $1${2:+  ($2)}" | tee -a "$REPORT"; }
fail() { FAILED=$((FAILED+1)); echo "FAIL  $1${2:+  ($2)}" | tee -a "$REPORT"; }
check() { local name="$1"; shift; if "$@" >>"$OUT/run.log" 2>&1; then pass "$name"; else fail "$name"; fi; }
# a screenshot shows a picture (the blurred wallpaper), not a flat
# colour: the spread of its grey levels away from the centre
has_picture() { python3 - "$OUT/$1.png" <<'PY'
import sys
from PIL import Image, ImageStat
im = Image.open(sys.argv[1]).convert('L')
w, h = im.size
band = im.crop((0, int(h * 0.50), int(w * 0.30), int(h * 0.85)))
sys.exit(0 if ImageStat.Stat(band).stddev[0] > 3 else 1)
PY
}
die()  { log "ERROR: $*"; cleanup; exit 1; }

free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
SSH_PORT="$(free_port)"; HTTP_PORT="$(free_port)"; PROXY_PORT="$(free_port)"
SSH_OPTS=(-i "$KEY" -p "$SSH_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
          -o LogLevel=ERROR -o ConnectTimeout=5 -o BatchMode=yes)
vssh() { ssh "${SSH_OPTS[@]}" "$USER_NAME@127.0.0.1" "$@"; }
vsudo() { vssh "echo $USER_PASS | sudo -S -p '' sh -c $(printf '%q' "$*")"; }
# a command inside the user's graphical session: the environment of its
# cocon-panel (display, D-Bus, locale), not the one ssh brings from the host
SESSION_ENV='unset LANG LANGUAGE $(env | sed -n "s/^\(LC_[A-Z_]*\)=.*/\1/p");
  p=$(pgrep -u $(id -u) -nx cocon-panel || pgrep -u $(id -u) -nx cocon-session);
  while IFS= read -r -d "" v; do case "$v" in LANG=*|LANGUAGE=*|LC_*|DISPLAY=*|XAUTHORITY=*|DBUS_SESSION_BUS_ADDRESS=*|XDG_*|PATH=*) export "$v";; esac; done < /proc/$p/environ;' 
vx() { vssh "$SESSION_ENV $*"; }
qmp() { python3 "$HERE/qmp.py" "$QMP_SOCK" "$@"; }
shot() { qmp screendump "$OUT/$1.png" && log "screenshot $1.png"; }
# wait_for SECONDS COMMAND...: retry until the command succeeds
wait_for() { local t=$1; shift; local end=$((SECONDS+t)); until "$@" >/dev/null 2>&1; do
  [ $SECONDS -ge $end ] && return 1; sleep 2; done; }

HTTP_PID=""; QEMU_PID=""; PROXY_PID=""
# the VM's apt goes through aptproxy.py: package files are kept on the host
# (APT_CACHE, default $WORK/apt-cache) and not downloaded again next run
PROXY_CONF=/etc/apt/apt.conf.d/01gooseberry-test-proxy
# a VM left running must not point at the proxy that is about to stop
# Debian mirrors over plain HTTP through the caching proxy (apt checks the
# signatures and hashes as usual); other repositories (https) go direct
setup_proxy() {
  vsudo "sed -i 's#https://deb.debian.org#http://deb.debian.org#g; s#https://security.debian.org#http://security.debian.org#g' /etc/apt/sources.list.d/*.sources /etc/apt/sources.list /etc/apt/mirrors/*.list 2>/dev/null; \
    printf '%s\\n' 'Acquire::http::Proxy \"http://10.0.2.2:$PROXY_PORT\";' 'Acquire::https::Proxy \"DIRECT\";' > $PROXY_CONF"
}
unproxy() { vsudo "rm -f $PROXY_CONF" >/dev/null 2>&1; [ -n "$PROXY_PID" ] && kill "$PROXY_PID" 2>/dev/null; PROXY_PID=""; }
cleanup() {
  [ -n "$HTTP_PID" ] && kill "$HTTP_PID" 2>/dev/null
  [ -n "$PROXY_PID" ] && kill "$PROXY_PID" 2>/dev/null
  if [ -n "$QEMU_PID" ] && [ "${KEEP:-0}" != 1 ]; then
    qmp quit >/dev/null 2>&1 || kill "$QEMU_PID" 2>/dev/null
    sleep 2; rm -f "$RUN/disk.qcow2" "$RUN/disk2.qcow2"   # 2-3 GB per run; results stay
  fi
}
trap 'cleanup' INT TERM

echo "Cocon VM test $STAMP" > "$REPORT"
if [ -n "$INSTALLED" ]; then echo "Installed system: $INSTALLED (from $(sed -n 's/^ISO=//p' "$INSTALLED/env"))" >> "$REPORT"
elif [ -n "${APT_REPO:-}" ]; then echo "Packages from: $APT_REPO" >> "$REPORT"
else echo "Package: $(basename "$DEB")" >> "$REPORT"; fi
[ -z "$INSTALLED" ] && for f in "${GB_DEBS[@]}"; do echo "Package: $(basename "$f")" >> "$REPORT"; done
echo "VM: $MEM MiB, $CPUS CPUs" >> "$REPORT"
echo >> "$REPORT"

# ---------- base image ----------
if [ -z "$INSTALLED" ] && [ ! -f "$WORK/$IMG_NAME" ]; then
  log "Downloading $IMG_NAME"
  curl -fL -C - --progress-bar -o "$WORK/$IMG_NAME.part" "$IMG_URL/$IMG_NAME" || die "download failed"
  curl -fsSL -o "$WORK/SHA512SUMS" "$IMG_URL/SHA512SUMS" || die "checksum download failed"
  want="$(awk -v f="$IMG_NAME" '$2==f {print $1}' "$WORK/SHA512SUMS")"
  got="$(sha512sum "$WORK/$IMG_NAME.part" | cut -d' ' -f1)"
  [ -n "$want" ] && [ "$want" = "$got" ] || die "checksum mismatch"
  mv "$WORK/$IMG_NAME.part" "$WORK/$IMG_NAME"
fi
# The prepared base image (BASE_CACHE): named after what goes into it (the
# package lists, the names of our packages) and the week, so it is made
# again once a week and whenever the lists change
BASE_KEY=""; BASE_HIT=0
if [ -z "$INSTALLED" ] && [ -z "${APT_REPO:-}" ] && [ "${BASE_CACHE:-1}" = 1 ]; then
  BASE_KEY="$(printf '%s\n' "$IMG_NAME" "$DESKTOP" "$BROWSER" "$(sed -n '/^# recommended packages too/,/apt.log/p' "$0")" \
    "$(sed -n '/^if \[ "$DESKTOP" = 1 \]; then$/,/^fi$/p' "$0" | grep EXTRA=)" "$(date +%G-%V)" | sha256sum | cut -c1-12)"
  BASE="$WORK/base-$BASE_KEY.qcow2"
  [ -f "$BASE" ] && [ -f "$BASE.key" ] && BASE_HIT=1
fi

# ---------- fresh VM disk + cloud-init seed ----------
if [ -n "$INSTALLED" ]; then
  log "Installed system: $INSTALLED"
  qemu-img create -q -f qcow2 -F qcow2 -b "$INSTALLED/disk.qcow2" "$RUN/disk.qcow2" || die "qemu-img failed"
  cp "$INSTALLED/id_ed25519" "$KEY"; chmod 600 "$KEY"; ssh-keygen -y -f "$KEY" > "$KEY.pub"
elif [ "$BASE_HIT" = 1 ]; then
  log "Prepared base image: $BASE"
  qemu-img create -q -f qcow2 -F qcow2 -b "$BASE" "$RUN/disk.qcow2" 20G || die "qemu-img failed"
  cp "$BASE.key" "$KEY"; chmod 600 "$KEY"; ssh-keygen -y -f "$KEY" > "$KEY.pub"
else
  log "Base image: $WORK/$IMG_NAME"
  qemu-img create -q -f qcow2 -F qcow2 -b "$WORK/$IMG_NAME" "$RUN/disk.qcow2" 20G || die "qemu-img failed"
  ssh-keygen -q -t ed25519 -N '' -f "$KEY"
fi
cat > "$RUN/seed/meta-data" <<EOF
instance-id: cocon-test-$STAMP
local-hostname: cocon-test
EOF
cat > "$RUN/seed/user-data" <<EOF
#cloud-config
users:
  - name: $USER_NAME
    gecos: Gooseberry Tester
    groups: [sudo, audio, video, plugdev]
    shell: /bin/bash
    lock_passwd: false
    plain_text_passwd: $USER_PASS
    sudo: "ALL=(ALL) ALL"
    ssh_authorized_keys:
      - $(cat "$KEY.pub")
ssh_pwauth: false
locale: C.UTF-8
timezone: UTC
package_update: false
EOF
: > "$RUN/seed/vendor-data"
python3 -m http.server "$HTTP_PORT" --bind 127.0.0.1 --directory "$RUN/seed" \
  >"$RUN/http.log" 2>&1 &
HTTP_PID=$!
python3 "$HERE/aptproxy.py" "$PROXY_PORT" "${APT_CACHE:-$WORK/apt-cache}" >"$RUN/aptproxy.log" 2>&1 &
PROXY_PID=$!

# ---------- boot ----------
DISPLAY_OPT=(-display none)
# The guest picks its screen size from the virtual card's EDID: 1280x800
# headless (the size the checks and screenshots expect); with GUI=1 the
# host's screen size (GUI_RES=WxH to choose), so the window is not
# stretched to fit.
VGA_RES=1280x800
# GUI=1 grabs the keyboard while the pointer is over the VM window, so
# Super and Super+A reach the guest, not the host's desktop (GNOME may
# ask once to let the window inhibit its shortcuts).
#
# TOUCHPAD=host: the laptop's touchpad goes to the VM as is (virtio input
# passthrough), so two/three/four-finger gestures reach the guest instead
# of the host's desktop. The host has no touchpad until the VM stops. The
# event device must be readable and writable by the user: once per boot,
#   pkexec setfacl -m u:$USER:rw /dev/input/eventN
TP_OPT=()
if [ "${TOUCHPAD:-}" = host ]; then
  TP_DEV="$(awk '/^N:/ { n = tolower($0) }
    /^H:/ && n ~ /touchpad/ { for (i = 1; i <= NF; i++) if ($i ~ /^event[0-9]+$/) { print "/dev/input/" $i; exit } }' /proc/bus/input/devices)"
  [ -n "$TP_DEV" ] || die "TOUCHPAD=host: no touchpad in /proc/bus/input/devices"
  [ -r "$TP_DEV" ] && [ -w "$TP_DEV" ] ||
    die "TOUCHPAD=host: cannot open $TP_DEV; once per boot: pkexec setfacl -m u:$USER:rw $TP_DEV"
  TP_OPT=(-device "virtio-input-host-pci,evdev=$TP_DEV")
fi
# GUI=1: a window to watch, full screen unless FULLSCREEN=0 (Ctrl+Alt+F
# leaves and re-enters full screen; the guest is scaled to fit)
if [ "${GUI:-0}" = 1 ]; then
  VGA_RES="${GUI_RES:-$(xrandr --current 2>/dev/null | sed -n 's/.* current \([0-9]*\) x \([0-9]*\),.*/\1x\2/p' | head -1)}"
  case "$VGA_RES" in [0-9]*x[0-9]*) ;; *) VGA_RES=1280x800 ;; esac
  # the card needs a width in multiples of 8 (1366 shows a skewed picture)
  VGA_RES="$(( ${VGA_RES%x*} / 8 * 8 ))x${VGA_RES#*x}"
  if [ "${FULLSCREEN:-1}" = 1 ]; then
    DISPLAY_OPT=(-display gtk,full-screen=on,zoom-to-fit=on,grab-on-hover=on)
  else
    DISPLAY_OPT=(-display gtk,grab-on-hover=on)
  fi
fi
FW_OPT=()
[ "${SECBOOT:-0}" = 1 ] && UEFI=1
if [ "${UEFI:-0}" = 1 ]; then
  VARS=/usr/share/OVMF/OVMF_VARS_4M.fd; CODE=/usr/share/OVMF/OVMF_CODE_4M.fd
  # Secure Boot: the SMM build of OVMF with Microsoft's keys enrolled
  [ "${SECBOOT:-0}" = 1 ] && { VARS=/usr/share/OVMF/OVMF_VARS_4M.ms.fd; CODE=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd
    FW_OPT=(-machine q35,smm=on -global driver=cfi.pflash01,property=secure,value=on); }
  if [ -n "$INSTALLED" ] && [ -f "$INSTALLED/ovmf-vars.fd" ]; then cp "$INSTALLED/ovmf-vars.fd" "$RUN/ovmf-vars.fd"
  else cp "$VARS" "$RUN/ovmf-vars.fd" || die "OVMF not found (package ovmf)"; fi
  FW_OPT+=(-drive if=pflash,format=raw,readonly=on,file="$CODE"
          -drive if=pflash,format=raw,file="$RUN/ovmf-vars.fd")
fi
qemu-system-x86_64 -name cocon-test -enable-kvm -cpu host -m "$MEM" -smp "$CPUS" \
  "${FW_OPT[@]}" \
  -drive file="$RUN/disk.qcow2",if=virtio,format=qcow2 \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:"$SSH_PORT"-:22 \
  -smbios "type=1,serial=ds=nocloud;s=http://10.0.2.2:$HTTP_PORT/" \
  -vga none -device "VGA,edid=on,xres=${VGA_RES%x*},yres=${VGA_RES#*x}" -usb -device usb-tablet "${TP_OPT[@]}" "${DISPLAY_OPT[@]}" \
  -audiodev none,id=snd0 -device intel-hda -device hda-duplex,audiodev=snd0 \
  -qmp unix:"$QMP_SOCK",server=on,wait=off \
  -serial file:"$OUT/serial.log" &
QEMU_PID=$!
log "VM started (pid $QEMU_PID, ssh port $SSH_PORT)"
[ -n "${TP_DEV:-}" ] && log "host touchpad $TP_DEV passed to the VM (back on the host when it stops)"

if [ -n "$INSTALLED" ]; then
  # the installed system's own boot (its GRUB menu, splash and greeter),
  # recorded from power on as run.sh records the reboot below
  FRAMES="$OUT/boot"; mkdir -p "$FRAMES"
  ( n=0; while [ ! -e "$FRAMES/stop" ] && [ $n -lt 400 ]; do
      n=$((n+1)); qmp screendump "$FRAMES/frame-$(printf %04d $n).png" >/dev/null 2>&1
      sleep 0.5; done ) &
  FRAMES_PID=$!
  if [ -n "${LUKS_PASS:-}" ]; then
    # encrypted install: GRUB asks for the passphrase before its menu
    # (the root holds /boot); the initramfs then unlocks with a key file.
    # A second prompt (the splash's) is answered too, and reported.
    sleep 25; shot 00-luks-prompt
    qmp type "$LUKS_PASS\n" >/dev/null 2>&1
    if ! wait_for 150 vssh true; then
      shot 00-luks-second-prompt
      log "no ssh 150 s after the passphrase: typing it again (second prompt)"
      qmp type "$LUKS_PASS\n" >/dev/null 2>&1
      echo "NOTE  encrypted boot asked for the passphrase twice" >> "$REPORT"
    fi
  fi
  wait_for 300 vssh true || die "no ssh after 5 min (see $OUT/serial.log)"
  setup_proxy || die "could not set up the apt proxy"
  scp "${SSH_OPTS[@]/-p/-P}" "$HERE/vtouchpad.py" "$USER_NAME@127.0.0.1:/tmp/" >/dev/null || die "scp failed"
  vsudo "install -D -m 644 /tmp/vtouchpad.py /usr/local/lib/gooseberry-tests/vtouchpad.py"
  check "package installed" vssh "dpkg -s cocon gooseberry-desktop | grep -c '^Status: install ok installed' | grep -qx 2"
  # the Gooseberry apt repository comes with the ISO (gooseberry-live
  # 0.5.4): the update notifier also offers new Gooseberry packages
  check "installed system: Gooseberry apt repository configured and signed" vsudo "grep -qx 'URIs: https://gooseberryos.org/apt' /etc/apt/sources.list.d/gooseberry.sources && gpg --show-keys /usr/share/keyrings/gooseberry-archive-keyring.asc 2>/dev/null | grep -q 1199C23AD5B78F8053907EA091F50419C0C58D3F && apt-get update 2>&1 | grep -q 'gooseberryos.org/apt trixie InRelease' && apt-cache policy gooseberry-settings | grep -q gooseberryos.org"
  check "cocon-lock is setuid root" vssh "[ \"\$(stat -c %a:%U /usr/bin/cocon-lock)\" = 4755:root ]"
  check "PAM services present" vssh "test -f /etc/pam.d/cocon-dm -a -f /etc/pam.d/cocon-dm-autologin"
  check "x-terminal-emulator is xfce4-terminal" vssh "[ \"\$(readlink -f /usr/bin/x-terminal-emulator)\" = /usr/bin/xfce4-terminal.wrapper ]"
  check "cocon-dm enabled as display-manager.service" \
    vssh "[ \"\$(readlink -f /etc/systemd/system/display-manager.service)\" = /usr/lib/systemd/system/cocon-dm.service ]"
  check "GRUB uses the gooseberry theme" vsudo "grep -q 'theme=.*/boot/grub/themes/gooseberry/theme.txt' /boot/grub/grub.cfg && test -f /boot/grub/themes/gooseberry/background.jpg"
  check "GRUB hides the Loading lines" vsudo "grep -q 'set color_normal=black/black' /boot/grub/grub.cfg"
else
wait_for 300 vssh true || die "no ssh after 5 min (see $OUT/serial.log)"
log "ssh up, waiting for cloud-init"
vssh "cloud-init status --wait" >>"$OUT/run.log" 2>&1

# ---------- install ----------
log "Installing X, test tools and $(basename "$DEB") (this downloads packages)"
EXTRA=""
if [ -n "${APT_REPO:-}" ]; then
  # the steps of the home page: key, deb822 source, then apt
  vsudo "curl -fsSLo /usr/share/keyrings/gooseberry-archive-keyring.asc '$APT_KEY' && \
    printf 'Types: deb\nURIs: %s\nSuites: trixie\nComponents: main\nSigned-By: /usr/share/keyrings/gooseberry-archive-keyring.asc\n' \
      '$APT_REPO' > /etc/apt/sources.list.d/gooseberry.sources" >>"$OUT/run.log" 2>&1 \
    || die "could not add the apt repository $APT_REPO"
  PKGS="cocon"
  [ "$DESKTOP" = 1 ] && PKGS="gooseberry-desktop gooseberry-boot gooseberry-welcome"
else
  scp "${SSH_OPTS[@]/-p/-P}" "$DEB" "$USER_NAME@127.0.0.1:/tmp/cocon.deb" >/dev/null || die "scp failed"
  PKGS=/tmp/cocon.deb
fi
if [ "$DESKTOP" = 1 ]; then
  scp "${SSH_OPTS[@]/-p/-P}" "${GB_DEBS[@]}" "$HERE/vtouchpad.py" "$USER_NAME@127.0.0.1:/tmp/" >/dev/null || die "scp failed"
  for f in "${GB_DEBS[@]}"; do EXTRA="$EXTRA /tmp/$(basename "$f")"; done
  # test tools: virtual touchpad, xinput, XSETTINGS reader, D-Bus monitor
  EXTRA="$EXTRA python3-evdev python3-gi gir1.2-gtk-3.0 xinput dbus-bin"
  # Wi-Fi checks: an access point with DHCP on a virtual radio
  EXTRA="$EXTRA hostapd dnsmasq-base"
fi
setup_proxy || die "could not set up the apt proxy"
# recommended packages too, as a plain `apt install` gives users (Mesa, SVG loader)
APT_INSTALL="export DEBIAN_FRONTEND=noninteractive; apt-get update -q && \
  apt-get install -y -q -o APT::Install-Recommends=true xserver-xorg-core xserver-xorg-input-libinput dbus-user-session \
    fonts-dejavu-core adwaita-icon-theme xdotool wmctrl x11-utils x11-xserver-utils xdg-utils pkexec libglib2.0-bin $BROWSER $PKGS $EXTRA"
vsudo "$APT_INSTALL" >"$OUT/apt.log" 2>&1 || die "apt-get failed (see $OUT/apt.log)"
if [ -n "$BASE_KEY" ] && [ "$BASE_HIT" = 0 ]; then
  # Save the prepared base: everything but our own packages (purged, their
  # dependencies stay), taken as an external snapshot of the running VM;
  # then our packages go back in, as before
  log "Saving the prepared base image for the next runs ($(basename "$BASE"))"
  OURS="$(vssh "dpkg-query -W -f='\${Package}\n' 'cocon*' 'gooseberry-*' openbox libobrender32v5 libobt2v5 2>/dev/null" | tr '\n' ' ')"
  if vsudo "DEBIAN_FRONTEND=noninteractive apt-get purge -y -q $OURS && apt-get clean && rm -rf /home/$USER_NAME/.cache && sync" >>"$OUT/apt.log" 2>&1 &&
     qmp snapshot virtio0 "$RUN/disk2.qcow2" >>"$OUT/run.log" 2>&1; then
    rm -f "$WORK"/base-*.qcow2 "$WORK"/base-*.qcow2.key
    cp --sparse=always "$RUN/disk.qcow2" "$BASE.part" && mv "$BASE.part" "$BASE" && cp "$KEY" "$BASE.key"
  else log "could not save the prepared base image (see apt.log)"; fi
  vsudo "$APT_INSTALL" >>"$OUT/apt.log" 2>&1 || die "apt-get failed (see $OUT/apt.log)"
fi
# the virtual touchpad must survive the reboot (/tmp is cleared)
[ "$DESKTOP" = 1 ] && vsudo "install -D -m 644 /tmp/vtouchpad.py /usr/local/lib/gooseberry-tests/vtouchpad.py"
if [ -n "${APT_REPO:-}" ]; then
  check "apt repository signature accepted" vsudo "apt-get update 2>&1 | grep -qF '$APT_REPO trixie InRelease' && ! apt-get update 2>&1 | grep -qiE '^(W|E):'"
  check "cocon comes from the apt repository" vssh "apt-cache policy cocon | grep -A1 '^ \*\*\*' | grep -q '$APT_REPO'"
fi
check "package installed" vssh "dpkg -s cocon | grep -q '^Status: install ok installed'"
check "cocon-lock is setuid root" vssh "[ \"\$(stat -c %a:%U /usr/bin/cocon-lock)\" = 4755:root ]"
check "cocon-dm unit shipped but not enabled" vssh "[ \"\$(systemctl is-enabled cocon-dm)\" = disabled ]"
check "PAM services present" vssh "test -f /etc/pam.d/cocon-dm -a -f /etc/pam.d/cocon-dm-autologin"
check "wallpapers present" vssh "test -f /usr/share/cocon/wallpapers/slitaz-dark.jpg"
check "x-terminal-emulator available" vssh "test -x \"\$(readlink -f /usr/bin/x-terminal-emulator)\""
[ "$DESKTOP" = 1 ] && check "x-terminal-emulator is xfce4-terminal" vssh "[ \"\$(readlink -f /usr/bin/x-terminal-emulator)\" = /usr/bin/xfce4-terminal.wrapper ]"

# ---------- make cocon-dm the display manager, reboot ----------
vsudo "echo /usr/bin/cocon-dm > /etc/X11/default-display-manager; systemctl enable cocon-dm" \
  >>"$OUT/run.log" 2>&1
check "cocon-dm enabled as display-manager.service" \
  vssh "[ \"\$(readlink -f /etc/systemd/system/display-manager.service)\" = /usr/lib/systemd/system/cocon-dm.service ]"
if [ "$DESKTOP" = 1 ]; then
  # The cloud image sends the console to the serial port too and skips
  # the GRUB menu, which a laptop does not: keep Plymouth on the screen
  # only and show the (themed) menu for 2 seconds on the screen, as there.
  vsudo "printf '%s\n' \
    'GRUB_CMDLINE_LINUX_DEFAULT=\"\$GRUB_CMDLINE_LINUX_DEFAULT plymouth.ignore-serial-consoles\"' \
    'GRUB_TIMEOUT=2' 'GRUB_TIMEOUT_STYLE=menu' 'unset GRUB_TERMINAL' \
    'GRUB_TERMINAL_INPUT=\"console serial\"' 'GRUB_TERMINAL_OUTPUT=gfxterm' \
    > /etc/default/grub.d/zz-gooseberry-test.cfg && update-grub" >>"$OUT/run.log" 2>&1
  check "GRUB uses the gooseberry theme" vsudo "grep -q 'theme=.*/boot/grub/themes/gooseberry/theme.txt' /boot/grub/grub.cfg && test -f /boot/grub/themes/gooseberry/background.jpg"
  check "GRUB hides the Loading lines" vsudo "grep -q 'set color_normal=black/black' /boot/grub/grub.cfg"
fi
log "Rebooting the VM"
# Boot recorded as screenshots, every half second, until the greeter is up
FRAMES="$OUT/boot"
mkdir -p "$FRAMES"
if [ "$DESKTOP" = 1 ]; then
  ( n=0; while [ ! -e "$FRAMES/stop" ] && [ $n -lt 400 ]; do
      n=$((n+1)); qmp screendump "$FRAMES/frame-$(printf %04d $n).png" >/dev/null 2>&1
      sleep 0.5; done ) &
  FRAMES_PID=$!
fi
vsudo "systemctl reboot" >/dev/null 2>&1
sleep 10
wait_for 240 vssh true || die "VM did not come back after reboot"
fi   # INSTALLED

# ---------- greeter ----------
if wait_for 90 vssh "pgrep -f 'cocon-dm --greeter'"; then
  pass "greeter running at boot"
else
  fail "greeter running at boot"
  vsudo "journalctl -b -u cocon-dm --no-pager" > "$OUT/cocon-dm.journal" 2>&1
fi
if [ "$DESKTOP" = 1 ]; then
  sleep 3
  touch "$FRAMES/stop"; wait "$FRAMES_PID" 2>/dev/null
  # Xorg keeps the splash image (-background none) only with glamor; a
  # VM display without it shows black until the greeter draws
  if vsudo "grep -q 'glamor initialized' /var/log/Xorg.0.log"; then MAX_BLACK=0; else MAX_BLACK=1; fi
  GRUB=1 MAX_BLACK=$MAX_BLACK python3 "$HERE/bootframes.py" "$FRAMES" > "$FRAMES/report.txt" 2>&1
  rc=$?
  cat "$FRAMES/report.txt" >> "$OUT/run.log"
  first=$(sed -n 's/^first=\([0-9]*\) last=\([0-9]*\) next=\([0-9]*\)$/\1/p' "$FRAMES/report.txt")
  last=$(sed -n 's/^first=\([0-9]*\) last=\([0-9]*\) next=\([0-9]*\)$/\2/p' "$FRAMES/report.txt")
  next=$(sed -n 's/^first=\([0-9]*\) last=\([0-9]*\) next=\([0-9]*\)$/\3/p' "$FRAMES/report.txt")
  frame() { ls "$FRAMES"/frame-*.png | sed -n "$(( $1 + 1 ))p"; }
  grubf=$(sed -n 's/^grub=\([0-9]*\)$/\1/p' "$FRAMES/report.txt")
  [ -n "$grubf" ] && cp "$(frame "$grubf")" "$OUT/00-grub.png"
  # GRUB fonts are 1-bit bitmaps: sharp only at a real resolution, not
  # an 800x600 menu stretched by the screen (gooseberry-boot 0.5.3). BIOS
  # only: on UEFI GRUB keeps the firmware's mode, the panel's own size on
  # real computers (OVMF starts at 800x600)
  [ -n "$grubf" ] && [ "${UEFI:-0}" != 1 ] && check "GRUB menu at 1024x768 or more" python3 -c "
import sys
from PIL import Image
w, h = Image.open(sys.argv[1]).size
print(w, h)
sys.exit(0 if w >= 1024 and h >= 768 else 1)" "$OUT/00-grub.png"
  if [ -n "$first" ]; then
    cp "$(frame $(( (first + last) / 2 )))" "$OUT/00a-boot-splash.png"
    cp "$(frame "$next")" "$OUT/00b-after-splash.png"
  fi
  if [ $rc -ne 1 ]; then pass "boot splash: logo and progress bar" "$(grep -o '^[0-9]* splash frames' "$FRAMES/report.txt")"
  else fail "boot splash: logo and progress bar" "see boot/report.txt"; fi
  if [ $rc -eq 0 ]; then pass "boot: themed GRUB menu, no text up to the splash, no console or black frame before the greeter"
  else fail "boot: themed GRUB menu, no text up to the splash, no console or black frame before the greeter" "$(tail -1 "$FRAMES/report.txt")"; fi
  check "kernel command line has quiet splash" vssh "grep -qw splash /proc/cmdline && grep -qw quiet /proc/cmdline"
  check "kernel errors stay off the console (loglevel 3)" vssh "awk '{exit \$1 != 3}' /proc/sys/kernel/printk"
  check "Plymouth theme is gooseberry" vssh "[ \"\$(/usr/sbin/plymouth-set-default-theme)\" = gooseberry ]"
  check "initramfs holds the gooseberry theme" vsudo 'lsinitramfs /boot/initrd.img-$(uname -r) | grep -q plymouth/themes/gooseberry/watermark.png'
  check "X started with -background none (splash kept)" vssh "pgrep -a Xorg | grep -q -- '-background none'"
  check "Plymouth has quit" vssh "! plymouth --ping"
fi
sleep 5
shot 01-greeter
check "login screen on the Gooseberry background (greeter.conf)" has_picture 01-greeter

# ---------- manual mode (try.sh): stop here, leave the VM running ----------
if [ "${MANUAL:-0}" = 1 ]; then
  # the virtual touchpad, for swipes from the host (try.sh swipe ...)
  [ "$DESKTOP" = 1 ] && vsudo "modprobe uinput; rm -f /tmp/vtp.fifo; nohup python3 /usr/local/lib/gooseberry-tests/vtouchpad.py /tmp/vtp.fifo >/tmp/vtp.log 2>&1 &" >/dev/null 2>&1
  cat > "${TRY_ENV:-$WORK/try.env}" <<EOF2
TRY_RUN=$RUN
TRY_OUT=$OUT
TRY_PID=$QEMU_PID
TRY_SSH_PORT=$SSH_PORT
TRY_KEY=$KEY
TRY_QMP=$QMP_SOCK
TRY_USER=$USER_NAME
TRY_PASS=$USER_PASS
EOF2
  kill "$HTTP_PID" 2>/dev/null; unproxy
  log "VM ready for manual testing (login $USER_NAME / $USER_PASS)"
  exit 0
fi

# cocon-dm follows screen changes (patch 0027): shrink the screen, grow it
# back, the greeter must cover it all again (its right part too)
log "Greeter after a screen size change"
GXA='a=$(pgrep -a Xorg | grep -o -- "-auth [^ ]*" | head -1 | cut -d" " -f2); export DISPLAY=:0 XAUTHORITY=$a'
GOUT=$(vsudo "$GXA; xrandr | awk '/ connected/{print \$1; exit}'" 2>/dev/null)
GMODE=$(vsudo "$GXA; xrandr | awk '/\\*/{print \$1; exit}'" 2>/dev/null)
vsudo "$GXA; xrandr --output $GOUT --mode 1024x768" >/dev/null 2>&1; sleep 3
vsudo "$GXA; xrandr --output $GOUT --mode $GMODE" >/dev/null 2>&1; sleep 4
shot 01b-greeter-resized
right_picture() { python3 - "$OUT/$1.png" <<'PY'
import sys
from PIL import Image, ImageStat
im = Image.open(sys.argv[1]).convert('L')
w, h = im.size
band = im.crop((int(w * 0.84), int(h * 0.50), w, int(h * 0.95)))
sys.exit(0 if ImageStat.Stat(band).stddev[0] > 3 else 1)
PY
}
if [ -n "$GOUT" ] && [ -n "$GMODE" ] && right_picture 01b-greeter-resized; then
  pass "login screen covers the screen again after a size change" "$GOUT 1024x768 -> $GMODE"
else fail "login screen covers the screen again after a size change" "output '$GOUT' mode '$GMODE'"; fi

log "Wrong password at the greeter"
qmp type 'wrongpassword\n'; sleep 6
if vsudo "journalctl -b -u cocon-dm --no-pager" | grep -q "failed login"; then
  pass "wrong password refused"
else
  fail "wrong password refused"
fi
shot 02-greeter-wrong-password

# Restart while an update is installed (logind refuses, for root too): the
# login screen says so and stays (the same process), a second click gives
# it up, and nothing restarts when the update is finished
log "Restart at the greeter during an update"
greeter_pid() { vssh "pgrep -of 'cocon-dm --greeter'; cat /proc/sys/kernel/random/boot_id" | tr '\n' ' '; }
greeter_restart() { vsudo "$GXA; eval \$(xdotool getdisplaygeometry --shell); xdotool mousemove \$((WIDTH - 215)) \$((HEIGHT - 37)); sleep 0.3; xdotool click 1" >>"$OUT/run.log" 2>&1; }
if [ "$DESKTOP" = 1 ]; then
  GP="$(greeter_pid)"
  vsudo "systemd-run -q --unit gb-lock --collect systemd-inhibit --what=shutdown --mode=block --who=APT --why=test sleep 60" >>"$OUT/run.log" 2>&1; sleep 1
  greeter_restart; sleep 4; shot 02b-greeter-restart-waits
  if [ -n "$GP" ] && [ "$(greeter_pid)" = "$GP" ] && ! cmp -s "$OUT/02-greeter-wrong-password.png" "$OUT/02b-greeter-restart-waits.png"; then
    pass "login screen: Restart waits for an update"
  else fail "login screen: Restart waits for an update"; fi
  greeter_restart; sleep 1; vsudo "systemctl stop gb-lock" >>"$OUT/run.log" 2>&1; sleep 6
  if [ -n "$GP" ] && [ "$(greeter_pid)" = "$GP" ]; then pass "login screen: a second click gives the restart up"
  else fail "login screen: a second click gives the restart up"; fi
fi

log "Logging in through the greeter"
qmp type "$USER_PASS\\n"
SESSION=""
get_session() { SESSION="$(vssh "loginctl list-sessions --no-legend" | awk -v u="$USER_NAME" '$3==u && $4=="seat0" {print $1; exit}')"; [ -n "$SESSION" ]; }
if wait_for 60 get_session; then pass "login creates a seat0 logind session" "session $SESSION"
else fail "login creates a seat0 logind session"; fi
get_session
props="$(vssh "loginctl show-session $SESSION -p Type -p Class -p State -p Service -p VTNr -p Seat -p Display" 2>/dev/null)"
echo "$props" >> "$OUT/run.log"
# the first X server runs on Plymouth's VT (tty1) with the splash, else vt7
XVT=7; [ "$DESKTOP" = 1 ] && XVT=1
for want in Type=x11 Class=user State=active Service=cocon-dm Seat=seat0 VTNr=$XVT; do
  if grep -qx "$want" <<<"$props"; then pass "session $want"; else fail "session $want" "$(tr '\n' ' ' <<<"$props")"; fi
done
check "runtime dir /run/user/UID" vssh 'test -d /run/user/$(id -u) -a -O /run/user/$(id -u)'

for p in cocon-session cocon-panel cocon-dock cocon-files cocon-polkit; do
  if wait_for 40 vssh "pgrep -u $USER_NAME -x $p"; then pass "$p running"; else fail "$p running"; fi
done
sleep 6
shot 03-desktop

# ---------- Gooseberry Welcome, shown once at the first login ----------
if [ "$DESKTOP" = 1 ]; then
  log "Gooseberry Welcome"
  welcome_win() { vx "xdotool search --onlyvisible --classname gooseberry-welcome | head -1" | grep -q .; }
  welcome_gone() { ! welcome_win; }
  if wait_for 30 welcome_win; then
    pass "Welcome opens at the first login"
    sleep 2; shot 03w1-welcome
    # Enter presses the focused Next button (Get Started, Next, Start Using)
    for pg in 2-look 3-profiles 4-features 5-tips; do
      vx "xdotool search --onlyvisible --classname gooseberry-welcome windowactivate; sleep 0.5; xdotool key Return" >/dev/null 2>&1
      sleep 2; shot 03w$pg
    done
    vx "xdotool search --onlyvisible --classname gooseberry-welcome windowactivate; sleep 0.5; xdotool key Return" >/dev/null 2>&1
    check "Welcome closes with Start Using Gooseberry" wait_for 10 welcome_gone
    check "Welcome is not shown again (welcome-done)" \
      vssh "test -f ~/.config/gooseberry/welcome-done && gooseberry-welcome --first-run"
  else
    fail "Welcome opens at the first login" "$(vx 'wmctrl -l' 2>&1 | tr '\n' ' ')"
  fi
  vx "pkill -u $USER_NAME -f '^/usr/bin/python3 /usr/bin/gooseberry-welcome'" >/dev/null 2>&1
fi

# ---------- desktop checks ----------
# The dock hides while a normal window is open: close the welcome
# window, the dock must then show up by itself.
vx "pkill -u $USER_NAME -x cocon-welcome" >/dev/null 2>&1
dock_mapped() { vx 'for w in $(xdotool search --classname cocon-dock); do xwininfo -id $w | grep -q IsViewable && exit 0; done; exit 1'; }
if wait_for 20 dock_mapped; then pass "dock shows on an empty desktop"
else fail "dock shows on an empty desktop"; fi
sleep 2; shot 03b-dock-shown
if [ "$DESKTOP" = 1 ]; then
  # idle memory right after login, before the checks open windows
  sleep 20
  USED=$(vssh "awk '/^MemTotal:/{t=\$2} /^MemAvailable:/{a=\$2} END{print int((t-a)/1024)}' /proc/meminfo")
  vssh "free -m; ps -eo rss,comm --sort=-rss | head -25" > "$OUT/memory.txt" 2>&1
  if [ -n "$USED" ] && [ "$USED" -le "$MEM_BUDGET" ]; then pass "memory after login within budget" "$USED MiB used of $MEM MiB, budget $MEM_BUDGET"
  else fail "memory after login within budget" "$USED MiB used of $MEM MiB, budget $MEM_BUDGET"; fi
fi
# The session locks after 10 minutes without input, and a slow download in
# the checks takes longer. Only the idle timer is reset: cocon-lock-watch
# keeps running. The loop ends with the X server.
vx "(setsid sh -c 'while xset s reset; do sleep 60; done' >/dev/null 2>&1 </dev/null &)" >/dev/null 2>&1
convert "$OUT/03b-dock-shown.png" -gravity south -crop 100%x18%+0+0 +repage "$OUT/03b-dock.png" 2>/dev/null

# ---------- dock on the left (cocon patch 0008) ----------
log "Dock on the left"
vssh 'cat > /tmp/dockgeo; chmod +x /tmp/dockgeo' <<'EOF'
#!/bin/sh
# prints "xid x y width height" of the mapped dock window
for w in $(xdotool search --classname cocon-dock); do
  xwininfo -id "$w" | grep -q IsViewable || continue
  xwininfo -id "$w" | awk -v id="$w" '/Absolute upper-left X/{x=$4} /Absolute upper-left Y/{y=$4}
    /Width:/{w=$2} /Height:/{h=$2} END{print id, x, y, w, h}'
  exit 0
done
exit 1
EOF
read -r ROOT_W ROOT_H < <(vx "xwininfo -root" | awk '/Width:/{w=$2} /Height:/{h=$2} END{print w, h}')
dock_geo() { vx /tmp/dockgeo 2>/dev/null; }
dock_conf() { vx "mkdir -p ~/.config/cocon && printf '[dock]\n$*\n' > ~/.config/cocon/dock.conf"; }
dock_left_full() { dock_geo | awk -v H="$ROOT_H" '$2==0 && $3>0 && $3<80 && $3+$5==H {ok=1} END{exit !ok}'; }
dock_conf 'position=left'
if wait_for 15 dock_left_full; then pass "left dock: x=0, full height under the panel" "$(dock_geo)"
else fail "left dock: x=0, full height under the panel" "$(dock_geo)"; fi
read -r DOCK_ID DOCK_X DOCK_Y DOCK_W DOCK_H < <(dock_geo)
check "left dock reserves its width (_NET_WM_STRUT_PARTIAL)" \
  vx "xprop -id $DOCK_ID _NET_WM_STRUT_PARTIAL | grep -q '= $DOCK_W, 0, 0, 0, $DOCK_Y, $((ROOT_H - 1)),'"
# a maximized window must start right of the dock
# (xmessage: a plain normal window that pkill closes; cocon-files is single instance)
vx "nohup xmessage -title coconMaxTest 'maximize test' >/dev/null 2>&1 &"
if wait_for 20 vx "xdotool search --onlyvisible --name coconMaxTest"; then
  vx 'w=$(xdotool search --onlyvisible --name coconMaxTest | head -1); wmctrl -i -r $w -b add,maximized_vert,maximized_horz' >>"$OUT/run.log" 2>&1
  sleep 2
  MAX_X=$(vx 'w=$(xdotool search --onlyvisible --name coconMaxTest | head -1); xwininfo -id $w' | awk '/Absolute upper-left X/{print $4}')
  if [ -n "$MAX_X" ] && [ "$MAX_X" -ge "$DOCK_W" ]; then pass "maximized window starts right of the dock" "x=$MAX_X, dock width $DOCK_W"
  else fail "maximized window starts right of the dock" "x=$MAX_X, dock width $DOCK_W"; fi
  check "left dock stays shown beside a maximized window" dock_left_full
  shot 03c-dock-left-maximized
else
  fail "test window opens (maximize test)"
fi
# Show Applications sits at the foot of the dock and opens cocon-dash
vx "xdotool mousemove $((DOCK_W / 2)) $((DOCK_Y + DOCK_H - DOCK_W / 2)) click 1" >>"$OUT/run.log" 2>&1
if wait_for 15 vx "xdotool search --onlyvisible --classname cocon-dash"; then pass "Show Applications opens the dash"
else fail "Show Applications opens the dash"; fi
sleep 1; shot 03d-dock-show-applications
# the first open after login shows the app grid at once (cocon patch
# 0030: the page was hidden before the first show), on the dimmed
# wallpaper like the overview
check "first Show Applications shows the app icons on the dimmed wallpaper" python3 - "$OUT/03d-dock-show-applications.png" <<'PY'
import sys
from PIL import Image, ImageStat
im = Image.open(sys.argv[1]).convert('L')
w, h = im.size
grid = im.crop((int(w * .2), int(h * .18), int(w * .95), int(h * .7)))
st = ImageStat.Stat(grid)
print('grid stddev %.1f mean %.1f' % (st.stddev[0], st.mean[0]))
sys.exit(0 if st.stddev[0] > 15 and st.mean[0] < 110 else 1)
PY
vx "cocon-dash --hide; xdotool mousemove $((ROOT_W / 2)) $((ROOT_H / 2))" >>"$OUT/run.log" 2>&1
# intellihide: hidden while the maximized window covers it, back once it closes
dock_conf 'position=left\nautohide=true'
if wait_for 15 eval '! dock_mapped'; then pass "auto-hide: a covering window hides the left dock"
else fail "auto-hide: a covering window hides the left dock" "$(dock_geo)"; fi
vx "pkill -u $USER_NAME -x xmessage" >>"$OUT/run.log" 2>&1
if wait_for 15 dock_left_full; then pass "auto-hide: the left dock returns on an empty desktop"
else fail "auto-hide: the left dock returns on an empty desktop" "$(dock_geo)"; fi
# back to the package default: bottom, centered (Gooseberry: left,
# from /etc/xdg/cocon/dock.conf)
vx "printf '[dock]\n' > ~/.config/cocon/dock.conf"
dock_bottom() { dock_geo | awk -v H="$ROOT_H" '$2>0 && $3+$5>H-30 && $5<200 {ok=1} END{exit !ok}'; }
if [ "$DESKTOP" = 1 ]; then
  if wait_for 15 dock_left_full; then pass "dock on the left without a user setting (gooseberry-settings)" "$(dock_geo)"
  else fail "dock on the left without a user setting (gooseberry-settings)" "$(dock_geo)"; fi
elif wait_for 15 dock_bottom; then pass "dock back at the bottom without a setting" "$(dock_geo)"
else fail "dock back at the bottom without a setting" "$(dock_geo)"; fi

if [ -n "$BROWSER" ] || [ "$DESKTOP" = 1 ]; then
  check "a web browser is installed" vx "xdg-settings get default-web-browser | grep -q ."
fi
check "Terminal launcher installed" vssh "grep -q '^Exec=x-terminal-emulator' /usr/share/applications/cocon-terminal.desktop"

# Shells started by a terminal (any x-terminal-emulator): their parent is
# not sshd, systemd or another shell. term_cwds prints their directories.
TERM_SHELLS='for p in $(pgrep -u $(id -u) -x bash); do pp=$(ps -o ppid= -p $p | tr -d " "); c=$(ps -o comm= -p $pp); case "$c" in sshd*|systemd|bash|sh|"") ;; *) echo "$pp $p $(readlink /proc/$p/cwd)";; esac; done'
term_cwds() { vssh "$TERM_SHELLS" | cut -d' ' -f3-; }
# Kill both the terminal and its shell: some terminals ignore SIGTERM.
close_terms() { vssh "$TERM_SHELLS" | cut -d' ' -f1,2 | tr ' ' '\n' | sort -u | xargs -r vssh kill -KILL 2>/dev/null; sleep 2; }

log "Terminal from the launcher ($(vssh 'basename $(readlink -f /usr/bin/x-terminal-emulator)'))"
close_terms
vx "nohup gio launch /usr/share/applications/cocon-terminal.desktop >/dev/null 2>&1 &"
has_term() { [ -n "$(term_cwds)" ]; }
if wait_for 30 has_term; then pass "Terminal launcher opens a terminal"
else fail "Terminal launcher opens a terminal"; fi
sleep 2; shot 04-terminal
close_terms

log "Files: Open Terminal Here (F4)"
vx "mkdir -p /tmp/coconF4test; nohup cocon-files /tmp/coconF4test >/dev/null 2>&1 &"
if wait_for 20 vx "xdotool search --onlyvisible --name coconF4test"; then
  vx 'w=$(xdotool search --onlyvisible --name coconF4test | head -1); xdotool windowactivate --sync $w; sleep 1; xdotool key F4' >>"$OUT/run.log" 2>&1
  term_in_dir() { term_cwds | grep -qx /tmp/coconF4test; }
  if wait_for 30 term_in_dir; then pass "Open Terminal Here opens a shell in the folder"
  else fail "Open Terminal Here opens a shell in the folder" "$(term_cwds | tr '\n' ' ')"; fi
  sleep 2; shot 05-open-terminal-here
else
  fail "Files window opens"
fi
close_terms

log "Trash launcher"
check "trash backend works (gio list trash:///)" vx "gio list trash:/// >/dev/null"
vx "nohup gio launch /usr/share/applications/cocon-trash.desktop >/dev/null 2>&1 &"
if wait_for 20 vx "xdotool search --onlyvisible --name Trash"; then pass "Trash launcher opens the trash"
else fail "Trash launcher opens the trash"; fi
sleep 2; shot 06-trash

check "cocon-prefs --apply runs" vx "timeout 20 cocon-prefs --apply"

[ "$DESKTOP" = 1 ] && . "$HERE/desktop-checks.sh"

# pkexec from the ssh login would ask the agent of the ssh session (none):
# start it outside, in a user scope, so polkit uses the graphical session
log "pkexec password card (cocon-polkit)"
check "one polkit agent in the session (no lxpolkit next to cocon-polkit)" \
  vssh "! pgrep -u $USER_NAME -x lxpolkit"
card_up() { vx "xdotool search --onlyvisible --classname cocon-polkit" >/dev/null 2>&1; }
card_waits() { card_up && ! vssh "test -e /tmp/pkexec.rc"; }
card_gone() { ! card_up; }
vx 'rm -f /tmp/pkexec.rc; (systemd-run --user --scope --quiet sh -c "pkexec /bin/true; echo \$? > /tmp/pkexec.rc") >/dev/null 2>&1 &'
sleep 5; shot 07-polkit-dialog
check "the polkit card is up (cocon-polkit window)" card_up
# a wrong password: said on the card, asked again
qmp type "not-the-password\\n"; sleep 5; shot 07b-polkit-wrong-password
check "a wrong password keeps the card up, pkexec still waits" card_waits
qmp type "$USER_PASS\\n"
if wait_for 20 vssh "grep -qx 0 /tmp/pkexec.rc"; then pass "pkexec asks and authorizes through cocon-polkit"
else fail "pkexec asks and authorizes through cocon-polkit" "rc=$(vssh 'cat /tmp/pkexec.rc' 2>/dev/null)"; fi
check "the card is gone after the password" card_gone
# Escape: pkexec is refused (126: not authorized / dismissed)
vx 'rm -f /tmp/pkexec.rc; (systemd-run --user --scope --quiet sh -c "pkexec /bin/true; echo \$? > /tmp/pkexec.rc") >/dev/null 2>&1 &'
wait_for 15 vx "xdotool search --onlyvisible --classname cocon-polkit"; sleep 1
qmp key esc
if wait_for 15 vssh "grep -qx 126 /tmp/pkexec.rc"; then pass "Escape on the polkit card refuses (pkexec 126)"
else fail "Escape on the polkit card refuses (pkexec 126)" "rc=$(vssh 'cat /tmp/pkexec.rc' 2>/dev/null)"; fi

log "cocon-su through sudo"
vx "rm -f /tmp/su.out; (cocon-su id -u > /tmp/su.out 2>&1; echo rc=\$? >> /tmp/su.out) >/dev/null 2>&1 &"
sleep 4; shot 08-cocon-su
# the desktop shows dimmed around the password card (cocon patch 0031),
# not a black screen
check "cocon-su: dimmed desktop around a card" python3 - "$OUT/08-cocon-su.png" <<'PY'
import sys
from PIL import Image, ImageStat
im = Image.open(sys.argv[1]).convert('L')
w, h = im.size
edge = ImageStat.Stat(im.crop((0, h // 4, w // 5, h * 3 // 4)))
print('edge mean %.1f stddev %.1f' % (edge.mean[0], edge.stddev[0]))
sys.exit(0 if edge.mean[0] > 4 and edge.stddev[0] > 1.5 else 1)
PY
qmp type "$USER_PASS\\n"
if wait_for 20 vssh "grep -qx 0 /tmp/su.out"; then pass "cocon-su runs a command as root (sudo)"
else fail "cocon-su runs a command as root (sudo)" "$(vssh 'tr "\n" " " < /tmp/su.out' 2>/dev/null)"; fi

log "Screen lock"
vx "rm -f /tmp/lock.rc; (cocon-lock; echo \$? > /tmp/lock.rc) >/dev/null 2>&1 &"
sleep 4
if vssh "pgrep -u $USER_NAME -x cocon-lock" >/dev/null; then pass "cocon-lock locks the screen"; else fail "cocon-lock locks the screen"; fi
shot 09-locked
check "lock screen on the Gooseberry background (lock.conf)" has_picture 09-locked
qmp type "$USER_PASS\\n"
if wait_for 15 vssh "grep -qx 0 /tmp/lock.rc"; then pass "cocon-lock unlocks with the password"
else fail "cocon-lock unlocks with the password"; fi

# ---------- logout ----------
# two keyboard layouts for the login screen, as Settings writes them (root)
if [ "$DESKTOP" = 1 ]; then
  vsudo "cp -p /etc/default/keyboard /tmp/keyboard.before; cocon-prefs --xkb-set us,in ,mal" >>"$OUT/run.log" 2>&1
  check "login screen layouts: written to /etc/default/keyboard, the rest kept" \
    vssh "grep -qx 'XKBLAYOUT=\"us,in\"' /etc/default/keyboard && grep -qx 'XKBVARIANT=\",mal\"' /etc/default/keyboard && grep -q '^XKBMODEL=' /etc/default/keyboard && grep -q '^BACKSPACE=' /etc/default/keyboard"
  check "login screen layouts: only layout names are written" \
    vsudo "! cocon-prefs --xkb-set 'us\"; x' '' 2>/dev/null && grep -qx 'XKBLAYOUT=\"us,in\"' /etc/default/keyboard"
fi
log "Logging out"
vsudo "loginctl terminate-session $SESSION" >/dev/null 2>&1
gone() { ! vssh "loginctl show-session $SESSION -p State 2>/dev/null | grep -q active"; }
if wait_for 30 gone; then pass "logout ends the session"; else fail "logout ends the session"; fi
if wait_for 40 vssh "pgrep -f 'cocon-dm --greeter'"; then pass "greeter back after logout"; else fail "greeter back after logout"; fi
sleep 4; shot 10-greeter-after-logout
if [ "$DESKTOP" = 1 ]; then
  gkb() { vsudo "$GXA; xset -q" 2>/dev/null | grep -q 'Group 2: *on' && echo 2 || echo 1; }
  check "login screen layouts: loaded without a restart" vsudo "$GXA; setxkbmap -print | grep -q 'us+in(mal):2'"
  GK="$(gkb)"; qmp key meta_l+spc; sleep 1; GK="$GK $(gkb)"; shot 10b-greeter-layout-ml
  # the button with the name, left of the session's
  if python3 - "$OUT/10-greeter-after-logout.png" "$OUT/10b-greeter-layout-ml.png" <<'PY'
import sys
from PIL import Image, ImageChops
a, b = (Image.open(f).convert('L') for f in sys.argv[1:3])
w, h = a.size
box = (w - 520, h - 60, w - 445, h - 15)
sys.exit(0 if ImageChops.difference(a.crop(box), b.crop(box)).point(lambda v: v > 60 and 255).getbbox() else 1)
PY
  then pass "login screen layouts: the name of the one in use"; else fail "login screen layouts: the name of the one in use"; fi
  qmp key meta_l+spc; sleep 1; GK="$GK $(gkb)"
  if [ "$GK" = "1 2 1" ]; then pass "login screen layouts: Super+Space changes them"; else fail "login screen layouts: Super+Space changes them" "$GK"; fi
  vsudo "cocon-prefs --xkb-set us ''" >>"$OUT/run.log" 2>&1
  # (the installer writes the file without XKBOPTIONS; an empty one is the same)
  check "login screen layouts: back to one, the settings are as before" \
    vsudo "for f in /etc/default/keyboard /tmp/keyboard.before; do grep '^[A-Z]*=' \$f | grep -vx 'XKBOPTIONS=\"\"' | sort > /tmp/kb.\${f##*/}; done; [ -s /tmp/kb.keyboard ] && cmp /tmp/kb.keyboard /tmp/kb.keyboard.before"
fi

vsudo "journalctl -b -u cocon-dm --no-pager" > "$OUT/cocon-dm.journal" 2>&1
vssh "cat ~/.cache/cocon-dm-session.log ~/.xsession-errors" > "$OUT/session.log" 2>&1

# ---------- power off from the desktop ----------
# as a user does it: log in, quick settings, the power button, Shut Down
# (focused in the power dialog: Enter). The machine must go off: Debian
# has poweroff in /usr/sbin, out of a user's PATH (cocon-logout now asks
# systemctl). Not with KEEP=1, which leaves the VM running.
if [ "${KEEP:-0}" != 1 ]; then
  log "Shut Down from the power dialog"
  qmp type "$USER_PASS\\n"
  if wait_for 60 vssh "pgrep -u $USER_NAME -x cocon-panel"; then
    sleep 8
    vx "cocon-ctrl --show" >/dev/null 2>&1; sleep 2
    eval "$(vx 'for w in $(xdotool search --classname cocon-ctrl); do xwininfo -id $w | grep -q IsViewable && { xdotool getwindowgeometry --shell $w; break; }; done')"
    vx "xdotool mousemove $(( ${X:-0} + ${WIDTH:-0} - 38 )) $(( ${Y:-0} + ${HEIGHT:-0} - 36 )) click 1" >/dev/null 2>&1
    wait_for 10 vx "xdotool search --onlyvisible --name '^Leave\$'" >/dev/null 2>&1; sleep 1
    shot 24-power-off-dialog
    vx "xdotool key Return" >/dev/null 2>&1
    off() { ! kill -0 "$QEMU_PID" 2>/dev/null || grep -q '^State:.*Z' "/proc/$QEMU_PID/status" 2>/dev/null; }
    if wait_for 90 off; then pass "Shut Down in the power dialog powers the machine off"
    else fail "Shut Down in the power dialog powers the machine off"; fi
  else fail "Shut Down in the power dialog powers the machine off" "no session after the second login"; fi
fi

# ---------- result ----------
{ echo; echo "Passed: $PASSED  Failed: $FAILED"; echo "Results: $OUT"; } | tee -a "$REPORT"
# a page with the checks and every screenshot; opened in the browser
# when there is a desktop to show it on (SHOW=0: do not open)
if python3 "$HERE/gallery.py" "$OUT" >/dev/null 2>&1; then
  echo "Screenshots: $OUT/index.html"
  if [ "${SHOW:-1}" = 1 ] && { [ -n "${DISPLAY:-}" ] || [ -n "${WAYLAND_DISPLAY:-}" ]; }; then
    xdg-open "$OUT/index.html" >/dev/null 2>&1 &
  fi
fi
if [ "${KEEP:-0}" = 1 ]; then
  echo "VM left running: ssh ${SSH_OPTS[*]} $USER_NAME@127.0.0.1  (password $USER_PASS)"
  kill "$HTTP_PID" 2>/dev/null; unproxy
else
  cleanup; wait "$QEMU_PID" 2>/dev/null
  rm -rf "$RUN"
fi
[ "$FAILED" = 0 ]
