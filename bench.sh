#!/bin/bash
# Idle memory benchmark of desktop sessions in throwaway KVM virtual
# machines. Each desktop gets its own fresh Debian 13 VM with the same
# size, the same base packages and the same login manager (LightDM with
# autologin), so the desktop is the only difference.
#
# Usage: ./bench.sh [desktop...]      default: cocon lxqt lxqt-core
#
# Desktops:
#   gooseberry the Gooseberry desktop as users install it: the Cocon .deb
#              and the newest Gooseberry .debs (../gooseberry-desktop/dist)
#              and Openbox (../gooseberry-desktop/openbox/dist),
#              with their recommended packages
#   gnome      "gnome-core" with its recommended packages (GNOME on
#              Wayland, started by LightDM like the others)
#   kde        "kde-plasma-desktop" with its recommended packages (Plasma on
#              Wayland, its default session)
#   xfce       "xfce4" with its recommended packages
#   cocon      the Cocon .deb (newest ../cocon/dist/cocon_*_amd64.deb or
#              $DEB), with its recommended packages
#   lxqt       the "lxqt" metapackage with its recommended packages
#              (what `apt install lxqt` gives), Openbox as window manager
#   lxqt-core  lxqt-core without recommended packages, plus Openbox,
#              QTerminal and PCManFM-Qt: the smallest usable LXQt
#
# Environment:
#   WORK=/var/tmp/gooseberry-vm   image cache, VM disks and results
#   MEM=2048 CPUS=2               VM size
#   SETTLE=90                     seconds of idle after login before measuring
#   SAMPLES=5 INTERVAL=10         memory samples, seconds apart (median kept)
#   GUI=1                         show the VM screen while it runs
#   WELCOME=done                  gooseberry, gnome, kde: the welcome tour
#                                 already seen; lxqt: Openbox already chosen
#                                 as window manager, as on every login after
#                                 the first (WELCOME=open: the first login)
#
# Needs: qemu-system-x86_64, qemu-img, /dev/kvm, python3, ssh, curl. No root.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-/var/tmp/gooseberry-vm}"
MEM="${MEM:-2048}"
CPUS="${CPUS:-2}"
SETTLE="${SETTLE:-90}"
SAMPLES="${SAMPLES:-5}"
INTERVAL="${INTERVAL:-10}"
WELCOME="${WELCOME:-done}"
DEB="${DEB:-$(ls -t "$(dirname "$HERE")"/cocon/dist/cocon_*_amd64.deb 2>/dev/null | head -1)}"
IMG_URL="https://cloud.debian.org/images/cloud/trixie/latest"
IMG_NAME="debian-13-generic-amd64.qcow2"
USER_NAME=gooseberry
USER_PASS=tour
DESKTOPS=("$@")
[ ${#DESKTOPS[@]} -gt 0 ] || DESKTOPS=(cocon lxqt lxqt-core)

for t in qemu-system-x86_64 qemu-img python3 ssh scp curl; do
  command -v "$t" >/dev/null || { echo "Missing: $t"; exit 2; }
done
[ -r /dev/kvm ] && [ -w /dev/kvm ] || { echo "No access to /dev/kvm"; exit 2; }
for d in "${DESKTOPS[@]}"; do
  case "$d" in
    cocon|gooseberry) [ -f "$DEB" ] || { echo "No Cocon .deb found (set DEB=)"; exit 2; } ;;
    lxqt|lxqt-core|gnome|kde|xfce) ;;
    *) echo "Unknown desktop: $d"; exit 2 ;;
  esac
done

STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="$WORK/bench-$STAMP"
mkdir -p "$OUT"
log() { echo "[$(date +%T)] $*" | tee -a "$OUT/bench.log"; }
free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
wait_for() { local t=$1; shift; local end=$((SECONDS+t)); until "$@" >/dev/null 2>&1; do
  [ $SECONDS -ge $end ] && return 1; sleep 2; done; }

# ---------- base image (shared with run.sh) ----------
if [ ! -f "$WORK/$IMG_NAME" ]; then
  log "Downloading $IMG_NAME"
  curl -fL -C - --progress-bar -o "$WORK/$IMG_NAME.part" "$IMG_URL/$IMG_NAME" || exit 1
  curl -fsSL -o "$WORK/SHA512SUMS" "$IMG_URL/SHA512SUMS" || exit 1
  want="$(awk -v f="$IMG_NAME" '$2==f {print $1}' "$WORK/SHA512SUMS")"
  got="$(sha512sum "$WORK/$IMG_NAME.part" | cut -d' ' -f1)"
  [ -n "$want" ] && [ "$want" = "$got" ] || { log "checksum mismatch"; exit 1; }
  mv "$WORK/$IMG_NAME.part" "$WORK/$IMG_NAME"
fi

# Runs inside the VM as root: one memory sample, "key value" lines.
# used = MemTotal - MemAvailable (what the kernel cannot give back).
# PSS splits shared pages between the processes that map them, so the
# per-process numbers add up to the real cost of the session.
MEASURE='
awk "/^MemTotal:/{t=\$2} /^MemAvailable:/{a=\$2} /^Shmem:/{s=\$2}
  END{printf \"used_mib %d\nshmem_mib %d\n\", (t-a)/1024, s/1024}" /proc/meminfo
tot=0; n=0
for p in $(pgrep -u '"$USER_NAME"'); do
  c=$(cat /proc/$p/comm 2>/dev/null) || continue
  # the measuring ssh login itself is not part of the desktop
  case "$c" in sshd*|sudo|sh|bash|sleep|awk|cat|pgrep|sort) continue ;; esac
  k=$(awk "/^Pss:/{print \$2}" /proc/$p/smaps_rollup 2>/dev/null)
  [ -n "$k" ] || continue
  tot=$((tot+k)); n=$((n+1)); echo "proc $k $c"
done
# Xwayland (GNOME) runs as the user: already in the session total
x=0; for p in $(pgrep -x Xorg); do x=$((x+$(awk "/^Pss:/{print \$2}" /proc/$p/smaps_rollup))); done
echo "user_pss_mib $((tot/1024))"
echo "user_procs $n"
echo "xorg_pss_mib $((x/1024))"
echo "all_procs $(ps -e --no-headers | wc -l)"
'

bench_one() {
  local desk="$1" D="$OUT/$1" RUN
  RUN="$(mktemp -d "$WORK/bench-run-XXXX")"
  mkdir -p "$D" "$RUN/seed"
  local KEY="$RUN/id_ed25519" QMP_SOCK="$RUN/qmp.sock"
  local SSH_PORT HTTP_PORT HTTP_PID QEMU_PID
  SSH_PORT="$(free_port)"; HTTP_PORT="$(free_port)"
  local SSH_OPTS=(-i "$KEY" -p "$SSH_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
                  -o LogLevel=ERROR -o ConnectTimeout=5 -o BatchMode=yes)
  vssh() { ssh "${SSH_OPTS[@]}" "$USER_NAME@127.0.0.1" "$@"; }
  vsudo() { vssh "echo $USER_PASS | sudo -S -p '' sh -c $(printf '%q' "$*")"; }
  qmp() { python3 "$HERE/qmp.py" "$QMP_SOCK" "$@"; }
  stop_vm() {
    kill "$HTTP_PID" 2>/dev/null
    qmp quit >/dev/null 2>&1 || kill "$QEMU_PID" 2>/dev/null
    wait "$QEMU_PID" 2>/dev/null
    rm -rf "$RUN"
  }

  log "== $desk: fresh VM (${MEM} MiB, $CPUS CPUs)"
  qemu-img create -q -f qcow2 -F qcow2 -b "$WORK/$IMG_NAME" "$RUN/disk.qcow2" 20G || return 1
  ssh-keygen -q -t ed25519 -N '' -f "$KEY"
  printf 'instance-id: bench-%s-%s\nlocal-hostname: bench\n' "$desk" "$STAMP" > "$RUN/seed/meta-data"
  cat > "$RUN/seed/user-data" <<EOF
#cloud-config
users:
  - name: $USER_NAME
    gecos: Bench Tester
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
  python3 -m http.server "$HTTP_PORT" --bind 127.0.0.1 --directory "$RUN/seed" >/dev/null 2>&1 &
  HTTP_PID=$!
  local DISPLAY_OPT=(-display none)
  [ "${GUI:-0}" = 1 ] && DISPLAY_OPT=(-display gtk)
  qemu-system-x86_64 -name "bench-$desk" -enable-kvm -cpu host -m "$MEM" -smp "$CPUS" \
    -drive file="$RUN/disk.qcow2",if=virtio,format=qcow2 \
    -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:"$SSH_PORT"-:22 \
    -smbios "type=1,serial=ds=nocloud;s=http://10.0.2.2:$HTTP_PORT/" \
    -vga std -usb -device usb-tablet "${DISPLAY_OPT[@]}" \
    -qmp unix:"$QMP_SOCK",server=on,wait=off -serial file:"$D/serial.log" &
  QEMU_PID=$!
  wait_for 300 vssh true || { log "$desk: no ssh"; stop_vm; return 1; }
  vssh "cloud-init status --wait" >/dev/null 2>&1

  # ---------- install: same base for every desktop ----------
  local BASE="xserver-xorg-core xserver-xorg-input-libinput xserver-xorg-video-fbdev dbus-user-session"
  BASE="$BASE fonts-dejavu-core lightdm lightdm-gtk-greeter openbox"
  local PKGS SESSION PANEL REC=""
  case "$desk" in
    cocon)
      scp "${SSH_OPTS[@]/-p/-P}" "$DEB" "$USER_NAME@127.0.0.1:/tmp/cocon.deb" >/dev/null || { stop_vm; return 1; }
      PKGS="/tmp/cocon.deb"; SESSION=Cocon; PANEL=cocon-panel
      echo "package $(basename "$DEB")" > "$D/info.txt" ;;
    gooseberry)
      local gbd gbv
      gbd="$(dirname "$HERE")/gooseberry-desktop/dist"
      gbv="$(ls -t "$gbd"/gooseberry-settings_*_all.deb | head -1 | sed 's/.*gooseberry-settings_\(.*\)_all.deb/\1/')"
      # every Gooseberry package of that version (0.6 added base, welcome
      # and archive-keyring, which gooseberry-desktop depends on)
      # and the patched Openbox of the Gooseberry repository
      local ob obv
      ob="$(dirname "$HERE")/gooseberry-desktop/openbox/dist"
      obv="$(ls -t "$ob"/openbox_*_amd64.deb | head -1 | sed 's/.*openbox_\(.*\)_amd64.deb/\1/')"
      scp "${SSH_OPTS[@]/-p/-P}" "$DEB" "$gbd"/gooseberry-*_"${gbv}"_all.deb "$ob"/*_"${obv}"_amd64.deb \
        "$USER_NAME@127.0.0.1:/tmp/" >/dev/null || { stop_vm; return 1; }
      PKGS="/tmp/$(basename "$DEB") $(cd "$gbd" && for f in gooseberry-*_"${gbv}"_all.deb; do printf '/tmp/%s ' "$f"; done)"
      PKGS="$PKGS $(cd "$ob" && for f in *_"${obv}"_amd64.deb; do printf '/tmp/%s ' "$f"; done)"
      SESSION=Cocon; PANEL=cocon-panel
      echo "package $(basename "$DEB") gooseberry $gbv openbox $obv" > "$D/info.txt" ;;
    gnome)
      PKGS="gnome-core"; SESSION=gnome; PANEL=gnome-shell
      echo "package gnome-core (with recommends)" > "$D/info.txt" ;;
    kde)
      PKGS="kde-plasma-desktop"; SESSION=plasma; PANEL=plasmashell
      echo "package kde-plasma-desktop (with recommends)" > "$D/info.txt" ;;
    xfce)
      PKGS="xfce4"; SESSION=xfce; PANEL=xfce4-panel
      echo "package xfce4 (with recommends)" > "$D/info.txt" ;;
    lxqt)
      PKGS="lxqt"; SESSION=lxqt; PANEL=lxqt-panel
      echo "package lxqt (with recommends)" > "$D/info.txt" ;;
    lxqt-core)
      PKGS="lxqt-core qterminal pcmanfm-qt"; SESSION=lxqt; PANEL=lxqt-panel; REC="--no-install-recommends"
      echo "package lxqt-core qterminal pcmanfm-qt (no recommends)" > "$D/info.txt" ;;
  esac
  log "$desk: installing base packages"
  vsudo "export DEBIAN_FRONTEND=noninteractive; apt-get update -q && apt-get install -y -q $BASE" \
    > "$D/apt.log" 2>&1 || { log "$desk: base install failed"; stop_vm; return 1; }
  local before after
  before="$(vssh "dpkg-query -W -f '\${Installed-Size}\n' | awk '{s+=\$1} END{print int(s/1024)}'")"
  log "$desk: installing $PKGS"
  # a post-install script that fails once (network-manager in the cloud
  # image) gets a second try
  vsudo "export DEBIAN_FRONTEND=noninteractive; apt-get install -y -q $REC $PKGS" >> "$D/apt.log" 2>&1 ||
    vsudo "export DEBIAN_FRONTEND=noninteractive; dpkg --configure -a; apt-get install -y -q -f" \
      >> "$D/apt.log" 2>&1 || { log "$desk: install failed (see $D/apt.log)"; stop_vm; return 1; }
  # the retry above can "succeed" without installing anything: check
  local want
  case "$desk" in gooseberry) want=gooseberry-desktop ;; cocon) want=cocon ;; *) want="${PKGS%% *}" ;; esac
  vssh "dpkg-query -W -f '\${Status}' $want 2>/dev/null | grep -q 'install ok installed'" ||
    { log "$desk: $want is not installed (see $D/apt.log)"; stop_vm; return 1; }
  after="$(vssh "dpkg-query -W -f '\${Installed-Size}\n' | awk '{s+=\$1} END{print int(s/1024)}'")"
  echo "disk_mib $((after - before))" >> "$D/info.txt"
  vssh "dpkg-query -W -f '\${Package} \${Version}\n'" > "$D/packages.txt"

  # LightDM with autologin for every desktop (lxqt pulls SDDM in: off)
  vsudo "mkdir -p /etc/lightdm/lightdm.conf.d
    printf '[Seat:*]\nautologin-user=$USER_NAME\nautologin-session=$SESSION\n' > /etc/lightdm/lightdm.conf.d/50-bench.conf
    echo /usr/sbin/lightdm > /etc/X11/default-display-manager
    systemctl disable sddm gdm3 2>/dev/null; systemctl enable --force lightdm" >> "$D/apt.log" 2>&1
  # WELCOME=done: the Welcome tour already seen, as on every login after
  # the first (it opens by itself only once); WELCOME=open keeps it
  if [ "$desk" = gooseberry ] && [ "$WELCOME" = done ]; then
    vssh "mkdir -p ~/.config/gooseberry && touch ~/.config/gooseberry/welcome-done" >/dev/null 2>&1
    echo "welcome done (tour already seen)" >> "$D/info.txt"
  fi
  if [ "$desk" = kde ] && [ "$WELCOME" = done ]; then
    vssh "mkdir -p ~/.config && printf '[General]\nLastSeenVersion=99.0.0\n' > ~/.config/plasma-welcomerc" >/dev/null 2>&1
    echo "welcome done (tour already seen)" >> "$D/info.txt"
  fi
  if [ "$desk" = gnome ] && [ "$WELCOME" = done ]; then
    vssh "dbus-run-session -- sh -c \"gsettings set org.gnome.shell welcome-dialog-last-shown-version '99.0'; sleep 1\"" >/dev/null 2>&1
    echo "welcome $(vssh "dbus-run-session -- gsettings get org.gnome.shell welcome-dialog-last-shown-version" 2>/dev/null) (tour already seen)" >> "$D/info.txt"
  fi
  # the lxqt package brings xfwm4 next to Openbox
  case "$desk" in lxqt*) if [ "$WELCOME" = done ]; then
    vssh "mkdir -p ~/.config/lxqt && printf '[General]\n__userfile__=true\nwindow_manager=openbox\n' > ~/.config/lxqt/session.conf" >/dev/null 2>&1
    echo "welcome done (window manager set to openbox)" >> "$D/info.txt"
  fi ;; esac
  log "$desk: rebooting into the session"
  vsudo "systemctl reboot" >/dev/null 2>&1
  sleep 10
  wait_for 240 vssh true || { log "$desk: no ssh after reboot"; stop_vm; return 1; }
  if ! wait_for 120 vssh "pgrep -u $USER_NAME -x $PANEL"; then
    log "$desk: $PANEL not running after autologin"
    qmp screendump "$D/failed.png" >/dev/null 2>&1
    vsudo "ps -eo pid,user,args" > "$D/ps.txt" 2>&1
    vsudo "journalctl -b --no-pager | grep -vE 'sshd|systemd-logind|session-[0-9]+[.]scope' | tail -400
      cat /home/$USER_NAME/.xsession-errors" > "$D/journal.txt" 2>&1
    stop_vm; return 1
  fi
  log "$desk: session up, idle for $SETTLE s"
  sleep "$SETTLE"
  qmp screendump "$D/desktop.png" >/dev/null 2>&1

  vssh "cat > /tmp/measure.sh" <<<"$MEASURE"
  for i in $(seq 1 "$SAMPLES"); do
    vsudo "sh /tmp/measure.sh" > "$D/sample-$i.txt" 2>&1
    [ "$i" -lt "$SAMPLES" ] && sleep "$INTERVAL"
  done
  vssh "free -m" > "$D/free.txt"
  vsudo "ps -eo pid,user,rss,comm --sort=-rss" > "$D/ps.txt" 2>&1
  # where the memory of the five biggest session processes goes: their
  # command line, environment variables that change it, totals and
  # biggest mappings by PSS
  vsudo 'for p in $(for q in $(pgrep -u '"$USER_NAME"'); do
      echo "$(awk "/^Pss:/{print \$2}" /proc/$q/smaps_rollup 2>/dev/null) $q"; done | sort -rn | head -5 | cut -d" " -f2); do
    echo "== $p $(tr "\0" " " < /proc/$p/cmdline)"
    tr "\0" "\n" < /proc/$p/environ | grep -E "^(GDK_|GTK_|LIBGL|MESA|XDG_SESSION|DESKTOP_SESSION|NO_AT_BRIDGE)" | sed "s/^/  env /"
    grep -E "^(Rss|Pss|Pss_Anon|Pss_File|Shared_Clean|Private_Dirty):" /proc/$p/smaps_rollup | sed "s/^/  /"
    awk "/^[0-9a-f]+-/{n=\$6} /^Pss:/{s[n]+=\$2} END{for(k in s) print s[k], (k==\"\"?\"[anon]\":k)}" /proc/$p/smaps | sort -rn | head -10 | sed "s/^/  /"
  done' > "$D/top-procs.txt" 2>&1
  vssh "systemctl --user list-units --type=service --state=running --no-legend" > "$D/user-services.txt" 2>&1
  stop_vm
  log "$desk: done"
}

for d in "${DESKTOPS[@]}"; do bench_one "$d" || log "$d: FAILED"; done

# ---------- report: medians of the samples ----------
python3 - "$OUT" "${DESKTOPS[@]}" <<'EOF' | tee "$OUT/report.md"
import os, sys, statistics, collections
out, desks = sys.argv[1], sys.argv[2:]
def info(d):
    r = {}
    p = os.path.join(out, d, "info.txt")
    if os.path.exists(p):
        for l in open(p):
            k, _, v = l.strip().partition(" ")
            r[k] = v
    return r
rows, tops = [], {}
for d in desks:
    samples = sorted(f for f in os.listdir(os.path.join(out, d)) if f.startswith("sample-")) if os.path.isdir(os.path.join(out, d)) else []
    if not samples:
        rows.append((d, None)); continue
    vals = collections.defaultdict(list); procs = collections.defaultdict(list)
    for s in samples:
        per = collections.Counter()
        for l in open(os.path.join(out, d, s)):
            f = l.split()
            if not f: continue
            if f[0] == "proc": per[f[2]] += int(f[1])
            elif len(f) == 2 and f[1].isdigit(): vals[f[0]].append(int(f[1]))
        for k, v in per.items(): procs[k].append(v)
    med = {k: int(statistics.median(v)) for k, v in vals.items()}
    rows.append((d, med))
    tops[d] = sorted(((int(statistics.median(v)) // 1024, k) for k, v in procs.items()), reverse=True)[:12]
print("# Idle desktop benchmark\n")
print("Fresh Debian 13 VM per desktop, %s MiB RAM, %s CPUs, LightDM autologin," % (os.environ.get("MEM", "2048"), os.environ.get("CPUS", "2")))
print("idle %s s after login, median of the samples.\n" % os.environ.get("SETTLE", "90"))
print("| Desktop | RAM used (MiB) | Session PSS (MiB) | Xorg PSS (MiB) | Session processes | All processes | Disk added (MiB) |")
print("|---|---|---|---|---|---|---|")
for d, m in rows:
    i = info(d)
    if m is None:
        print(f"| {d} | failed | | | | | |"); continue
    print(f"| {d} | {m.get('used_mib')} | {m.get('user_pss_mib')} | {m.get('xorg_pss_mib')} | {m.get('user_procs')} | {m.get('all_procs')} | {i.get('disk_mib','?')} |")
for d, t in tops.items():
    print(f"\n## {d}: biggest session processes (PSS MiB)\n")
    print(", ".join(f"{k} {v}" for v, k in t))
print(f"\nResults: {out}")
EOF
