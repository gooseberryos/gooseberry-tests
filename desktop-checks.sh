# Gooseberry desktop checks (Cocon, step 6), sourced by run.sh --desktop inside
# the logged-in session. Uses the helpers of run.sh: vssh, vsudo, vx,
# check, pass, fail, wait_for, shot, qmp, log, $OUT, $USER_NAME.

log "Gooseberry desktop checks"

# ---------- configuration layer ----------
check "XDG_CONFIG_DIRS starts with /etc/xdg/gooseberry in the session" \
  vx 'case "$XDG_CONFIG_DIRS" in /etc/xdg/gooseberry:*) exit 0;; *) echo "XDG_CONFIG_DIRS=$XDG_CONFIG_DIRS"; exit 1;; esac'
# Openbox sets _OB_CONFIG_FILE only for --config-file; otherwise it takes the
# first rc.xml in XDG_CONFIG_HOME, then XDG_CONFIG_DIRS (checked above)
OBCONF="$(vx 'xprop -root _OB_CONFIG_FILE' 2>/dev/null)"
if grep -q gooseberry <<<"$OBCONF" || ! vssh "test -e ~/.config/openbox/rc.xml"; then pass "Openbox reads the Gooseberry rc.xml" "$OBCONF"
else fail "Openbox reads the Gooseberry rc.xml" "$OBCONF"; fi
check "Openbox theme is Gooseberry" vx "xprop -root _OB_THEME | grep -q '\"Gooseberry\"'"

# ---------- system identity (gooseberry-base) ----------
check "os-release: ID=gooseberry, ID_LIKE=debian, codename trixie" \
  vssh '. /etc/os-release && [ "$ID" = gooseberry ] && [ "$ID_LIKE" = debian ] && [ "$VERSION_CODENAME" = trixie ] && case "$PRETTY_NAME" in "Gooseberry OS "*) ;; *) exit 1;; esac'
check "os-release version is the package version" \
  vssh '. /etc/os-release && [ "$VERSION_ID" = "$(dpkg-query -W -f "\${Version}" gooseberry-base)" ]'
check "hostnamectl names Gooseberry OS" vssh "hostnamectl | grep -q 'Operating System: Gooseberry OS'"
check "/etc/issue and issue.net name Gooseberry OS" vssh "grep -q '^Gooseberry OS' /etc/issue && grep -q '^Gooseberry OS' /etc/issue.net"
check "Debian's os-release, issue and issue.net diverted" \
  vssh "[ \$(dpkg-divert --list gooseberry-base | grep -c 'to /.*\.debian by gooseberry-base') = 3 ] && test -f /usr/lib/os-release.debian && test -f /etc/issue.debian"
check "/etc/debian_version untouched" vssh "dpkg -S /etc/debian_version | grep -q '^base-files:'"
check "GRUB_DISTRIBUTOR (EFI directory) stays Debian" \
  vssh "sh -c '. /etc/default/grub; for f in /etc/default/grub.d/*.cfg; do . \$f; done 2>/dev/null; case \$GRUB_DISTRIBUTOR in Debian*) ;; *) echo \$GRUB_DISTRIBUTOR; exit 1;; esac'"
check "GRUB menu entries say Gooseberry OS, not Debian" \
  vsudo "grep -q \"^menuentry 'Gooseberry OS GNU/Linux'\" /boot/grub/grub.cfg && ! grep -q \"menuentry 'Debian GNU/Linux\" /boot/grub/grub.cfg"
# gooseberry-boot's initramfs hook: drivers of absent graphics chips stay
# out, the driver of the one present stays in
check "initramfs: no amdgpu without AMD graphics, this machine's display driver kept" \
  vsudo "m=\$(basename \$(readlink -f /sys/class/drm/card0/device/driver/module)); l=\$(lsinitramfs /boot/initrd.img-\$(uname -r)); \
    echo \"\$l\" | grep -q \"/\$m.ko\" && { grep -qs '^0x1002' /sys/class/drm/card*/device/vendor || ! echo \"\$l\" | grep -q '/amdgpu.ko'; }"
# UEFI: Debian's shim and signed GRUB in /EFI/debian, as Secure Boot needs
if vssh "test -d /sys/firmware/efi"; then
  check "UEFI: shim and GRUB in /EFI/debian, no other EFI directory of ours" \
    vsudo "test -f /boot/efi/EFI/debian/shimx64.efi && test -f /boot/efi/EFI/debian/grubx64.efi && ! ls -d /boot/efi/EFI/[Gg]ooseberry* >/dev/null 2>&1"
  check "UEFI: a boot entry points at /EFI/debian/shimx64.efi" \
    vsudo "efibootmgr -v 2>/dev/null | grep -qi 'EFI.debian.shimx64.efi'"
fi
if [ "${SECBOOT:-0}" = 1 ]; then
  check "booted with Secure Boot on" \
    vsudo "dmesg | grep -qi 'secure boot enabled'"
fi
check "lsb_release names Gooseberry OS" vssh "! command -v lsb_release >/dev/null || lsb_release -ds | grep -q 'Gooseberry OS'"
vx "fastfetch --pipe >/tmp/fastfetch.txt 2>&1" >/dev/null 2>&1
if vssh "grep -q 'OS: Gooseberry OS' /tmp/fastfetch.txt"; then pass "fastfetch names Gooseberry OS"
else fail "fastfetch names Gooseberry OS" "$(vssh "grep -m2 -E 'OS|Host' /tmp/fastfetch.txt" 2>&1 | tr '\n' ' ')"; fi
check "fastfetch draws the Gooseberry logo" vssh "grep -qF \"'-.......-'\" /tmp/fastfetch.txt"
check "apt still works with the new os-release" vsudo "apt-get -qq update"
# the package again for the reinstall (/tmp of the install is gone after the reboot)
BASE_DEB=$(ls -t "$(dirname "$HERE")"/gooseberry-desktop/dist/gooseberry-base_*_all.deb 2>/dev/null | head -1)
[ -n "$BASE_DEB" ] && [ -z "${APT_REPO:-}" ] &&
  scp "${SSH_OPTS[@]/-p/-P}" "$BASE_DEB" "$USER_NAME@127.0.0.1:/var/tmp/gooseberry-base.deb" >/dev/null 2>&1
vssh 'cat > /tmp/base-roundtrip.sh' <<'EOF2'
set -e
deb=/var/tmp/gooseberry-base.deb
[ -f "$deb" ] || (cd /var/tmp && apt-get download gooseberry-base >/dev/null 2>&1 && mv gooseberry-base_*.deb "$deb")
trap 'dpkg-query -W -f "${db:Status-Status}" gooseberry-base | grep -qx installed || dpkg -i "$deb" >/dev/null 2>&1' EXIT
dpkg -r --force-depends gooseberry-base >/dev/null 2>&1
grep -q '^ID=debian' /etc/os-release
grep -q Debian /etc/issue
[ -z "$(dpkg-divert --list gooseberry-base)" ]
dpkg -i "$deb" >/dev/null 2>&1
grep -q '^ID=gooseberry' /etc/os-release
grep -q '^Gooseberry OS' /etc/issue
EOF2
check "removing gooseberry-base brings Debian's files back; reinstalling renames again" \
  vsudo "sh /tmp/base-roundtrip.sh"

# ---------- app grid entries ----------
# The entries the app grid shows: for each desktop file id the first file
# in XDG_DATA_DIRS wins (the Gooseberry overrides come first), without
# NoDisplay/Hidden entries and those meant only for other desktops.
vssh 'cat > /tmp/apps.sh' <<'EOF'
seen=" "
IFS=:; for d in ${XDG_DATA_DIRS:-/usr/local/share:/usr/share}; do
  for f in "$d"/applications/*.desktop; do
    [ -f "$f" ] || continue
    id=${f##*/}
    case "$seen" in *" $id "*) continue;; esac
    seen="$seen$id "
    grep -qE '^(NoDisplay|Hidden)=true' "$f" && continue
    grep -qx 'X-Cocon-AppGrid=false' "$f" && continue
    o=$(sed -n 's/^OnlyShowIn=//p' "$f" | head -1)
    [ -n "$o" ] && case ";$o" in *";$XDG_CURRENT_DESKTOP;"*) ;; *) continue;; esac
    n=$(sed -n 's/^NotShowIn=//p' "$f" | head -1)
    [ -n "$n" ] && case ";$n" in *";$XDG_CURRENT_DESKTOP;"*) continue;; esac
    echo "$id"
  done
done
EOF
APPS="$(vx 'sh /tmp/apps.sh' 2>/dev/null | sort)"
echo "$APPS" > "$OUT/app-grid.txt"
# the polkit agent without OpenGL (it sets GDK_GL=disable itself): GTK
# would load libGL, Mesa and LLVM into it when the X server offers GLX
check "cocon-polkit maps no libGL" \
  vssh 'p=$(pgrep -u $(id -u) -nx cocon-polkit) && ! grep -qE "libGL|libLLVM" /proc/$p/maps'
check "XDG_DATA_DIRS starts with /usr/share/gooseberry in the session" \
  vx 'case "$XDG_DATA_DIRS" in /usr/share/gooseberry:*) exit 0;; *) echo "XDG_DATA_DIRS=$XDG_DATA_DIRS"; exit 1;; esac'
HIDDEN_SHOWN=$(grep -xE 'picom|obconf|vim|zutty|xfce4-terminal-settings|cocon-terminal|cocon-ctrl|cocon-trash|cocon-logout' <<<"${APPS//.desktop/}" | tr '\n' ' ')
if [ -z "$HIDDEN_SHOWN" ]; then pass "app grid hides tools and duplicate entries" "$(wc -l <<<"$APPS") entries"
else fail "app grid hides tools and duplicate entries" "shown: $HIDDEN_SHOWN"; fi
check "app grid names: Files, Settings, Image Viewer, Text Editor" \
  vssh "grep -qx Name=Files /usr/share/applications/cocon-files.desktop && grep -qx Name=Settings /usr/share/applications/cocon-prefs.desktop && grep -qx 'Name=Image Viewer' /usr/share/applications/cocon-image.desktop && grep -qx 'Name=Text Editor' /usr/share/applications/cocon-edit.desktop"
# GNOME's icons: the Gooseberry icon theme answers Cocon's names with
# the GNOME application icons and Adwaita's symbolic ones, no green or
# orange Cocon drawings
check "icon theme Gooseberry has GNOME's icons (no Cocon drawings)" \
  vssh "grep -q \"GNOME's icons\" /usr/share/icons/Gooseberry/index.theme && ! grep -qiE '#55a845|#f09609' /usr/share/icons/Gooseberry/scalable/apps/cocon-files.svg && test -f /usr/share/icons/Gooseberry/symbolic/apps/cocon-dash-symbolic.svg && grep -qx 'gtk-icon-theme-name=Gooseberry' /etc/xdg/gtk-3.0/settings.ini"
check "Optional Features uses the GNOME Software icon" \
  vssh "grep -qx Icon=system-software-install /usr/share/applications/gooseberry-features.desktop && test -f /usr/share/icons/Gooseberry/scalable/apps/system-software-install.svg"
check "app grid shows the terminal and GNOME Web" \
  bash -c "grep -qx xfce4-terminal.desktop '$OUT/app-grid.txt' && grep -qx org.gnome.Epiphany.desktop '$OUT/app-grid.txt'"
check "no Advanced Network Configuration in the app grid" \
  bash -c "! grep -qx nm-connection-editor.desktop '$OUT/app-grid.txt'"
check "the terminal is called plain \"Terminal\" (no Xfce in the name)" \
  vssh "awk '/^\\[/{s=\$0} s==\"[Desktop Entry]\" && /^Name/' /usr/share/gooseberry/applications/xfce4-terminal.desktop | grep -qx Name=Terminal"
check "no Firefox in the base system" vssh "! dpkg -s firefox-esr 2>/dev/null | grep -q '^Status: install ok installed'"
# GIO's default handler: what the dock's browser icon and links open
HTTPS_DEFAULT='gio mime x-scheme-handler/https | sed -n "1s/.*: //p"'
check "GNOME Web is the default browser" vx "[ \"\$($HTTPS_DEFAULT)\" = org.gnome.Epiphany.desktop ]"
check "default dock: Files, browser, Terminal, Trash, Optional Features" \
  vssh "[ \"\$(grep -v '^#' /etc/xdg/gooseberry/cocon/favorites | tr '\n' ' ')\" = 'cocon-files.desktop x-cocon-web-browser.desktop x-cocon-terminal.desktop cocon-trash.desktop gooseberry-features.desktop ' ]"

# ---------- compositor ----------
vssh 'cat > /tmp/cmowner.py' <<'EOF'
# exit 0 when a compositor holds _NET_WM_CM_S0
import ctypes, sys
x = ctypes.cdll.LoadLibrary("libX11.so.6")
x.XOpenDisplay.restype = ctypes.c_void_p
x.XInternAtom.restype = ctypes.c_ulong
x.XGetSelectionOwner.restype = ctypes.c_ulong
d = ctypes.c_void_p(x.XOpenDisplay(None))
a = x.XInternAtom(d, b"_NET_WM_CM_S0", 0)
sys.exit(0 if x.XGetSelectionOwner(d, ctypes.c_ulong(a)) else 1)
EOF
composited() { vx "python3 /tmp/cmowner.py"; }
backend() { vx 'cat $XDG_RUNTIME_DIR/gooseberry-compositor 2>/dev/null'; }
if wait_for 20 composited; then pass "a compositor holds _NET_WM_CM_S0"
else fail "a compositor holds _NET_WM_CM_S0"; fi
check "picom started by cocon-session" vssh "pgrep -u $USER_NAME -x picom"
# the picom package's own autostart entry would start a second picom
check "one picom only (the package's autostart entry is hidden)" \
  vssh "[ \$(pgrep -u $USER_NAME -xc picom) -eq 1 ]"
B="$(backend)"
if [ "$B" = glx ] || [ "$B" = xrender ]; then pass "compositor backend recorded" "$B"
else fail "compositor backend recorded" "'$B'"; fi
# the VM has no GPU (llvmpipe): glx is only for hardware drivers
if [ "$B" = xrender ]; then pass "software OpenGL: the xrender backend is used"
else fail "software OpenGL: the xrender backend is used" "'$B'"; fi
# GTK picks an alpha visual once: the dock must have started after picom
check "the dock has an alpha visual (started after the compositor)" \
  vx 'for w in $(xdotool search --classname cocon-dock); do xwininfo -id $w | grep -q IsViewable && xwininfo -id $w | grep -q "Depth: 32" && exit 0; done; exit 1'
shot 11-gooseberry-desktop

log "Compositor fallback: glx unusable"
vx "pkill -u $USER_NAME -f '[g]ooseberry-compositor'; pkill -u $USER_NAME -x picom" >/dev/null 2>&1
wait_for 10 eval '! composited'
# libglvnd with an unknown vendor: picom cannot start its glx backend
vx "__GLX_VENDOR_LIBRARY_NAME=gooseberry-none nohup gooseberry-compositor >/tmp/comp-fallback.log 2>&1 &"
xrender_up() { [ "$(backend)" = xrender ] && composited; }
if wait_for 20 xrender_up; then pass "without glx the compositor falls back to xrender"
else fail "without glx the compositor falls back to xrender" "backend '$(backend)', $(vssh 'tr "\n" " " < /tmp/comp-fallback.log' 2>/dev/null)"; fi
check "the xrender fallback runs without blur" vssh "pgrep -u $USER_NAME -a picom | grep -q -- '--backend xrender --blur-method none'"
# back to the normal compositor
vx "pkill -u $USER_NAME -f '[g]ooseberry-compositor'; pkill -u $USER_NAME -x picom" >/dev/null 2>&1
wait_for 10 eval '! composited'
vx "nohup gooseberry-compositor >/dev/null 2>&1 &"
wait_for 20 composited

# ---------- the app grid opens in one step (patch 0018) ----------
# Recorded at 25 frames a second: the grid must not show at another
# width (fewer columns) and then jump.
vx "cocon-dash --hide" >/dev/null 2>&1; sleep 1
# pointer in a corner: a tile under it fades in its hover highlight and
# tooltip, which is not a layout change
vx "xdotool mousemove $((ROOT_W - 1)) $((ROOT_H - 1))" >/dev/null 2>&1
for n in 1 2; do
  python3 "$HERE/record.py" "$QMP_SOCK" "$OUT/dash-open-$n" 2.5 >/dev/null 2>&1 &
  rec=$!; sleep 0.5
  vx "cocon-dash --toggle" >/dev/null 2>&1
  wait $rec
  vx "cocon-dash --hide" >/dev/null 2>&1; sleep 1
  r="$(python3 "$HERE/stable.py" "$OUT/dash-open-$n" 2>&1)"; rc=$?
  echo "$r" > "$OUT/dash-open-$n.txt"
  rm -rf "$OUT/dash-open-$n"
  if [ $rc -eq 0 ]; then pass "app grid opens without a content shift (open $n)"
  else fail "app grid opens without a content shift (open $n)" "$(tail -1 "$OUT/dash-open-$n.txt")"; fi
done

# the overview (cocon patch 0021): drawn on the dimmed wallpaper, so a
# maximized white window behind it must not show through
vx "(nohup cocon-edit >/dev/null 2>&1 &)" >/dev/null 2>&1; sleep 3
# full GTK decorations (cocon patch 0023, gtk-frame-extents=true): the
# window gives its shadow's size, which GTK only does when the window
# manager is said to read it; else a 4 px solid frame
check "_GTK_FRAME_EXTENTS listed for GTK (gtk-frame-extents=true)" \
  vx "xprop -root _NET_SUPPORTED | grep -q _GTK_FRAME_EXTENTS"
check "a headerbar window draws full GTK decorations (frame extents set)" \
  vx "xprop -id \$(xdotool search --name 'Text Editor' | tail -1) _GTK_FRAME_EXTENTS | grep -q '= [1-9]'"
vx "wmctrl -r 'Text Editor' -b add,maximized_vert,maximized_horz" >/dev/null 2>&1; sleep 1
vx "cocon-dash --overview" >/dev/null 2>&1; sleep 3
check "the overview window is shown" vx "xdotool search --onlyvisible --name '^Cocon Dash\$'"
python3 "$HERE/qmp.py" "$QMP_SOCK" screendump "$OUT/overview.png" >/dev/null 2>&1
check "the overview hides the windows behind it (dark below the thumbnails)" \
  python3 -c "
import sys
from PIL import Image, ImageStat
im = Image.open('$OUT/overview.png').convert('L')
w, h = im.size
sys.exit(ImageStat.Stat(im.crop((40, int(h * 0.78), w - 40, int(h * 0.92)))).mean[0] >= 70)"
vx "cocon-dash --hide; wmctrl -c 'Text Editor'" >/dev/null 2>&1; sleep 1
# the panel's start button: Activities, the overview first (patch 0024)
vx "xdotool mousemove 26 14 click 1" >/dev/null 2>&1; sleep 2
python3 "$HERE/qmp.py" "$QMP_SOCK" screendump "$OUT/activities.png" >/dev/null 2>&1
check "the panel's start button opens the overview (dark, not the app grid)" \
  python3 -c "
import sys
from PIL import Image, ImageStat
im = Image.open('$OUT/activities.png').convert('L')
w, h = im.size
sys.exit(ImageStat.Stat(im.crop((40, int(h * 0.78), w - 40, int(h * 0.92)))).mean[0] >= 70)"
vx "xdotool mousemove 26 14 click 1" >/dev/null 2>&1; sleep 1
check "a second click closes it" vx "! xdotool search --onlyvisible --name '^Cocon Dash\$'"
# the desktop dots sit inside the Activities button, as GNOME's: a click
# on another desktop's dot opens the overview too, the desktop stays
vx "wmctrl -s 0" >/dev/null 2>&1; sleep 1
vx "xdotool mousemove 80 14 click 1" >/dev/null 2>&1; sleep 2
shot activities-dots
check "panel: a click on a desktop dot opens the overview, no switch" \
  vx "xdotool search --onlyvisible --name '^Cocon Dash\$' && [ \"\$(wmctrl -d | awk '\$2==\"*\"{print \$1}')\" = 0 ]"
vx "cocon-dash --hide" >/dev/null 2>&1; sleep 1
# park the pointer on the desktop: the touchpad tap check clicks where it is
vx "xdotool mousemove 640 400" >/dev/null 2>&1
# arrow keys in the app grid (patch 0024): Down chooses the first tile,
# Up goes back to the text, Right moves along the row, Enter launches the
# chosen tile. "terminal" finds Xfce Terminal (name match first, patch
# 0030), then Remote Connection and Settings (keyword matches): two steps
# right and two back left land on the terminal again.
vx "pkill -x xfce4-terminal; cocon-dash --toggle" >/dev/null 2>&1; sleep 2
vx "xdotool type --delay 60 terminal; sleep 0.5; xdotool key Down Up Down Right Right Left Left Return" >/dev/null 2>&1
check "app grid: arrow keys and Enter launch the chosen app" \
  wait_for 10 vx "xdotool search --onlyvisible --class xfce4-terminal"
vx "pkill -x xfce4-terminal; cocon-dash --hide" >/dev/null 2>&1; sleep 1

# Super+A: the app grid (Openbox key; Super alone is the overview)
vx "cocon-dash --hide; xdotool key super+a" >/dev/null 2>&1; sleep 2
shot super-a
# both pages are on the dimmed wallpaper (patch 0030); the root property
# tells them apart: 1 the overview, 2 the app grid
dash_page() { vx "xprop -root _COCON_DASH | grep -q ', $1\$'"; }
# no category list by default (patch 0050): nothing where its "All" pill was.
# Only the pill's left end is measured: the first app icon of the grid without
# categories sits where the middle of the pill was
pill() { python3 -c "
import sys
from PIL import Image, ImageStat
im = Image.open('$OUT/$1.png').convert('L')
w, h = im.size
m = lambda b: ImageStat.Stat(im.crop(b)).mean[0]
pill = m((int(w * .063), int(h * .185), int(w * .095), int(h * .215)))
side = m((int(w * .043), int(h * .185), int(w * .055), int(h * .215)))
print('pill %.1f beside %.1f' % (pill, side))
sys.exit(0 if pill - side > 5 else 1)"; }
check "Super+A opens the app grid" dash_page 2
# Super+A again closes the app grid, as GNOME's
vx "xdotool key super+a" >/dev/null 2>&1; sleep 2
check "Super+A again closes the app grid" vx "! xdotool search --onlyvisible --name '^Cocon Dash\$'"
# from the overview, Super+A goes to the app grid
vx "cocon-dash --overview" >/dev/null 2>&1; sleep 2
vx "xdotool key super+a" >/dev/null 2>&1; sleep 2
shot super-a-from-overview
check "Super+A in the overview opens the app grid" dash_page 2
vx "cocon-dash --hide" >/dev/null 2>&1; sleep 1
# Settings > Applications > Show categories (dash.conf)
vx "mkdir -p ~/.config/cocon; printf '[grid]\ncategories=true\n' > ~/.config/cocon/dash.conf; cocon-dash --show" >/dev/null 2>&1; sleep 2
shot app-grid-categories
check "app grid: the category list shows when it is turned on" pill app-grid-categories
vx "cocon-dash --hide; rm -f ~/.config/cocon/dash.conf; cocon-dash --show" >/dev/null 2>&1; sleep 2
shot app-grid
check "app grid: no category list by default" eval '! pill app-grid'
vx "cocon-dash --hide" >/dev/null 2>&1; sleep 1

# the dash covers the work area only (cocon patch 0028): the top panel
# and the dock (their struts) stay visible while it is open
vx "cocon-dash --overview" >/dev/null 2>&1; sleep 2
shot dash-workarea
WA="$(vx "xprop -root _NET_WORKAREA" 2>/dev/null | sed 's/.*= //' | cut -d, -f1-4 | tr -d ' ')"
DG="$(vx "eval \$(xdotool search --onlyvisible --name '^Cocon Dash\$' getwindowgeometry --shell | head -5); echo \$X,\$Y,\$WIDTH,\$HEIGHT" 2>/dev/null)"
check "the work area leaves the top panel and the dock out ($WA)" \
  test "$(cut -d, -f1 <<<"$WA")" -gt 0 -a "$(cut -d, -f2 <<<"$WA")" -gt 0
if [ -n "$WA" ] && [ "$DG" = "$WA" ]; then pass "the dash covers the work area: panel and dock stay visible" "$DG"
else fail "the dash covers the work area: panel and dock stay visible" "dash $DG, work area $WA"; fi
vx "cocon-dash --hide" >/dev/null 2>&1; sleep 1
# no app matches: the dash offers a web search; Enter opens DuckDuckGo
# with the text in the default browser (GNOME Web)
vx "pkill -x epiphany; cocon-dash --toggle" >/dev/null 2>&1; sleep 2
vx "xdotool type --delay 60 'zqxberry tea'" >/dev/null 2>&1; sleep 1
shot dash-web-search
vx "xdotool key Return" >/dev/null 2>&1
check "no app found: Enter searches the web (DuckDuckGo in the default browser)" \
  wait_for 20 vx "pgrep -a epiphany | grep -q 'duckduckgo.com/?q=zqxberry%20tea'"
check "the dash closes after the web search" vx "! xdotool search --onlyvisible --name '^Cocon Dash\$'"
vx "pkill -x epiphany; cocon-dash --hide" >/dev/null 2>&1
# the browser must be gone first: when its window closes, Openbox gives
# the focus back to an older window, and that must not happen while the
# dash is open (the typed text would go there)
wait_for 15 vx "! pgrep -x epiphany"; sleep 2

# search order (cocon patch 0030): a name match comes first. "terminal"
# is also a keyword of Remote Connection and Settings, which sort before
# Xfce Terminal: Enter must start the terminal
vx "pkill -x xfce4-terminal; pkill -x cocon-remote; cocon-dash --toggle" >/dev/null 2>&1; sleep 2
vx "xdotool type --delay 60 'terminal'" >/dev/null 2>&1; sleep 1
shot dash-search-order
vx "xdotool key Return" >/dev/null 2>&1
check "search: the app named after the text comes first (Enter starts Terminal)" \
  wait_for 15 vx "pgrep -x xfce4-terminal"
check "search: no other match started" vx "! pgrep -x cocon-remote && ! pgrep -x cocon-prefs"
vx "pkill -x xfce4-terminal; cocon-dash --hide" >/dev/null 2>&1; sleep 1

# running apps on the dock, none on the top bar (cocon -18, panel.conf
# [windows] list=false): Text Editor is no favorite, it gets an icon
# after a separator; a click on the focused app minimizes it
shot dock-before
vx "(nohup cocon-edit >/dev/null 2>&1 &)" >/dev/null 2>&1
wait_for 15 vx "xdotool search --onlyvisible --name 'Text Editor'"; sleep 2
shot dock-running
DOCK_ICON="$(python3 - "$OUT/dock-before.png" "$OUT/dock-running.png" <<'PY'
import sys
from PIL import Image, ImageChops
a = Image.open(sys.argv[1]).convert('L'); b = Image.open(sys.argv[2]).convert('L')
h = a.size[1]
diff = ImageChops.difference(a.crop((8, 40, 44, h - 60)), b.crop((8, 40, 44, h - 60)))
rows = [y for y in range(diff.size[1]) if max(diff.crop((0, y, diff.size[0], y + 1)).getdata()) > 60]
# the new icon: the lowest run of changed rows (dots may change above)
if rows:
    end = rows[-1]; start = end
    while start - 1 in rows: start -= 1
    if end - start >= 16:
        print(26, 40 + (start + end) // 2)
PY
)"
if [ -n "$DOCK_ICON" ]; then pass "dock: an open app that is no favorite gets an icon" "at $DOCK_ICON"
else fail "dock: an open app that is no favorite gets an icon"; fi
check "top bar: no window buttons (the dock lists the apps)" python3 -c "
import sys
from PIL import Image, ImageStat
im = Image.open('$OUT/dock-running.png').convert('L')
sys.exit(ImageStat.Stat(im.crop((140, 4, 520, 26))).stddev[0] > 12)"
EDW="$(vx "xdotool search --onlyvisible --name 'Text Editor' | tail -1")"
if [ -n "$DOCK_ICON" ] && [ -n "$EDW" ]; then
  vx "xdotool windowactivate --sync $EDW; sleep 0.5; xdotool mousemove $DOCK_ICON click 1" >/dev/null 2>&1; sleep 1.5
  check "dock: a click on the focused app minimizes it" \
    vx "xprop -id $EDW _NET_WM_STATE | grep -q HIDDEN"
  vx "xdotool mousemove $DOCK_ICON click 1" >/dev/null 2>&1; sleep 1.5
  check "dock: a second click brings it back" \
    vx "! xprop -id $EDW _NET_WM_STATE | grep -q HIDDEN"
  shot dock-app-back
fi
# with the overview open, a click on the dock or the top panel does its
# work and closes the overview (cocon patch 0047)
dash_open() { vx "xdotool search --onlyvisible --name '^Cocon Dash\$'" >/dev/null 2>&1; }
overview_open() { vx "cocon-dash --overview" >/dev/null 2>&1; sleep 2; dash_open || fail "the overview opens before: $1"; }
# the window $1 (a search of xdotool) is shown and has the focus
win_active() { vx "for w in \$(xdotool search --onlyvisible $1); do [ \$w = \$(xdotool getactivewindow) ] && exit 0; done; exit 1"; }
SW="$(vx "xdotool getdisplaygeometry" 2>/dev/null | cut -d' ' -f1)"; SW="${SW:-1280}"
if [ -n "$DOCK_ICON" ] && [ -n "$EDW" ]; then
  # the focused app too: brought up, not minimized
  vx "xdotool windowactivate --sync $EDW" >/dev/null 2>&1
  overview_open "dock, running app"
  vx "xdotool mousemove $DOCK_ICON click 1" >/dev/null 2>&1; sleep 1.5
  shot overview-dock-running
  check "overview: a dock click on a running app closes it" eval '! dash_open'
  check "overview: that app's window has the focus" win_active "--name 'Text Editor'"
  vx "wmctrl -s 1" >/dev/null 2>&1; sleep 1
  overview_open "dock, app on another desktop"
  vx "xdotool mousemove $DOCK_ICON click 1" >/dev/null 2>&1; sleep 1.5
  check "overview: a dock click on an app of another desktop closes it" eval '! dash_open'
  check "overview: that desktop and window are shown" \
    eval '[ "$(vx "xdotool get_desktop")" = 0 ] && win_active "--name '"'Text Editor'"'"'
fi
# Terminal, the third favorite, not running
vx "pkill -x xfce4-terminal" >/dev/null 2>&1; sleep 1
overview_open "dock, app not running"
vx "xdotool mousemove 25 143 click 1" >/dev/null 2>&1; sleep 0.7
check "overview: a dock click on an app that is not running closes it" eval '! dash_open'
check "overview: the app opens" wait_for 15 win_active "--class xfce4-terminal"
vx "pkill -x xfce4-terminal" >/dev/null 2>&1; sleep 1
# the popups stay: the closing overview must not take their focus away
panel_click() { # X NAME WINDOW
  overview_open "$2"
  vx "xdotool mousemove $1 14 click 1" >/dev/null 2>&1; sleep 2.5
  shot "overview-panel-${2// /-}"
  check "overview: a click on $2 closes it" eval '! dash_open'
  check "overview: $2 opens and stays open" win_active "$3"
}
panel_click $((SW - 88)) "quick settings" "--classname cocon-ctrl"
vx "cocon-ctrl --hide" >/dev/null 2>&1; sleep 1
panel_click $((SW / 2)) "the clock" "--name '^Cocon Calendar\$'"
vx "xdotool key Escape" >/dev/null 2>&1; sleep 1
panel_click $((SW - 27)) "the power button" "--name '^Leave\$'"
vx "xdotool key Escape" >/dev/null 2>&1; sleep 1
vx "pkill -x cocon-edit; xdotool mousemove 640 400" >/dev/null 2>&1; sleep 1

# the theme's icons and Adwaita's symbolic ones are SVG files
check "the SVG icon loader is installed (librsvg2-common)" \
  vssh "grep -q svg /usr/lib/x86_64-linux-gnu/gdk-pixbuf-2.0/2.10.0/loaders.cache"
check "picom keeps compositing under the dash" \
  vssh "grep -q \"unredir-if-possible-exclude.*Cocon Dash\" /etc/xdg/gooseberry/picom.conf"

# ---------- theme, fonts, icons ----------
xs() { vx "python3 -c 'import gi; gi.require_version(\"Gtk\",\"3.0\"); from gi.repository import Gtk; print(Gtk.Settings.get_default().get_property(\"$1\"))'" 2>/dev/null; }
check_xs() { local v; v="$(xs "$1")"; if [ "$v" = "$2" ]; then pass "XSETTINGS $1 = $2"; else fail "XSETTINGS $1 = $2" "'$v'"; fi; }
check_xs gtk-theme-name Gooseberry
check_xs gtk-icon-theme-name Gooseberry
check_xs gtk-font-name "Cantarell 11"
check_xs gtk-cursor-theme-name Adwaita
check "Cantarell font installed" vssh "fc-match Cantarell | grep -q Cantarell"
check "GTK theme files installed" vssh "test -f /usr/share/themes/Gooseberry/gtk-3.0/gtk.css -a -f /usr/share/themes/Gooseberry-Dark/openbox-3/themerc"

# Wallpaper brightness: mean of a desktop area away from the panel and dock
wall_mean() {
  shot "$1" >/dev/null
  convert "$OUT/$1.png" -crop 200x120+$((ROOT_W - 300))+$((ROOT_H / 2)) -colorspace Gray -format '%[fx:int(mean*255)]' info: 2>/dev/null
}
# Three modes (patch 0019): mixed, the default (light windows, dark top
# bar, dock and wallpaper), light and dark.
area_mean() {
  convert "$OUT/$1.png" -crop "$2" -colorspace Gray -format '%[fx:int(mean*255)]' info: 2>/dev/null
}
bar_mean() { area_mean "$1" "200x18+$((ROOT_W - 500))+6"; }
dock_mean() { area_mean "$1" "30x200+10+$((ROOT_H - 320))"; }
in_range() { [ -n "$1" ] && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; }
mode_shot() { # NAME LABEL WALL_MIN WALL_MAX BAR_MIN BAR_MAX DOCK_MIN DOCK_MAX
  local w p k
  # the windows of earlier checks aside: the wallpaper must be seen
  vx "wmctrl -k on" >/dev/null 2>&1; sleep 2
  w="$(wall_mean "$1")"; p="$(bar_mean "$1")"; k="$(dock_mean "$1")"
  vx "wmctrl -k off" >/dev/null 2>&1
  if in_range "$w" "$3" "$4"; then pass "$2: wallpaper" "brightness $w"; else fail "$2: wallpaper" "brightness $w"; fi
  if in_range "$p" "$5" "$6"; then pass "$2: top bar" "brightness $p"; else fail "$2: top bar" "brightness $p"; fi
  if in_range "$k" "$7" "$8"; then pass "$2: dock" "brightness $k"; else fail "$2: dock" "brightness $k"; fi
}
mode_shot 12-mixed-mode "mixed mode (default): dark wallpaper, dark top bar and dock" 0 70 0 50 0 100
check "the panel and the dock use the dark variant by default" \
  vssh "grep -qx 'style=dark' /etc/xdg/cocon/panel.conf && grep -qx 'style=dark' /etc/xdg/cocon/dock.conf"

# Gooseberry's Openbox (smooth title buttons), not Debian's; ours sorts above
# every Debian update, so it has to be rebuilt when Debian has a newer one
OBV="$(vssh "dpkg-query -W -f '\${Version}' openbox")"
case "$OBV" in *+gooseberry*) pass "Openbox is Gooseberry's" "$OBV" ;; *) fail "Openbox is Gooseberry's" "$OBV" ;; esac
OBD="$(vssh "apt-cache madison openbox | awk -F'|' '{gsub(/ /, \"\", \$2); print \$2}' | grep -v gooseberry | sed 's/+b[0-9]*\$//' | sort -V | tail -1")"
if [ -n "$OBD" ] && [ "$OBD" = "${OBV%+gooseberry*}" ]; then pass "it is based on Debian's newest Openbox" "$OBD"
else fail "it is based on Debian's newest Openbox (gooseberry-desktop/openbox/build.sh: BASE)" "Debian $OBD, ours $OBV"; fi
check "the theme has the pictures for smooth buttons" \
  vssh "test -s /usr/share/themes/Gooseberry/openbox-3/close@8x.xbm -a -s /usr/share/themes/Gooseberry-Dark/openbox-3/close@8x.xbm"
# GNOME's window title bars in mixed mode: light grey, dark title, only
# a close button (Openbox title layout "LC")
check "title bars: GNOME's headerbar grey with a close button only" \
  vssh "grep -qx 'window.active.title.bg.color: #ebebed' /usr/share/themes/Gooseberry/openbox-3/themerc && grep -q '<titleLayout>LC</titleLayout>' /etc/xdg/gooseberry/openbox/rc.xml"
# polish of gooseberry-desktop 0.5.3
check "login screen names the session Gooseberry (Cocon's file diverted)" \
  vssh "grep -qx 'Name=Gooseberry' /usr/share/xsessions/Cocon.desktop && test -f /usr/share/xsessions/Cocon.desktop.cocon && dpkg-divert --list /usr/share/xsessions/Cocon.desktop | grep -q gooseberry-settings"
# GNOME's greys (libadwaita, through adw-gtk3) with the Gooseberry accent
check "theme: GNOME's greys and the Gooseberry green (GTK 3 and GTK 4)" \
  vssh "T=/usr/share/themes; for t in Gooseberry Gooseberry-Dark; do grep -qx '@define-color accent_bg_color #2f7432;' \$T/\$t/gtk-3.0/gtk.css && grep -q -- '--accent-bg-color: #2f7432;' \$T/\$t/gtk-4.0/libadwaita-tweaks.css || exit 1; done; grep -qx '@define-color window_bg_color #fafafb;' \$T/Gooseberry/gtk-3.0/gtk.css && grep -qx '@define-color window_bg_color #222226;' \$T/Gooseberry-Dark/gtk-3.0/gtk.css"
check "top bar clock: 24-hour time whatever the language" vssh "grep -qx '24h=true' /etc/xdg/cocon/panel.conf"
check "System Monitor symbolic icon for the quick settings" \
  vssh "test -f /usr/share/icons/Gooseberry/symbolic/apps/utilities-system-monitor-symbolic.svg"
vx "(nohup cocon-edit >/dev/null 2>&1 &)" >/dev/null 2>&1; sleep 3
eval "$(vx "xdotool search --onlyvisible --name 'Text Editor' | tail -1 | xargs -I{} xdotool getwindowgeometry --shell {}")"
shot 12e-title-bar
# the title bar: the strip just above the client area (frame, not drawn by GTK)
TB="$(python3 -c "
from PIL import Image, ImageStat
im = Image.open('$OUT/12e-title-bar.png').convert('L')
x, y, w = ${X:-0}, ${Y:-0}, ${WIDTH:-0}
print(int(ImageStat.Stat(im.crop((x + w // 4, max(0, y - 12), x + w // 2, max(1, y - 4)))).mean[0]))" 2>/dev/null)"
if [ "${TB:-0}" -ge 200 ] 2>/dev/null; then pass "mixed mode: the window title bar is light, as GNOME's" "brightness $TB"
else fail "mixed mode: the window title bar is light, as GNOME's" "brightness '$TB'"; fi
vx "wmctrl -c 'Text Editor'" >/dev/null 2>&1; sleep 1

# GNOME's look for the quick settings: dark, as GNOME's
vx "cocon-ctrl --show" >/dev/null 2>&1; sleep 2
eval "$(vx 'for w in $(xdotool search --classname cocon-ctrl); do xwininfo -id $w | grep -q IsViewable && { xdotool getwindowgeometry --shell $w; break; }; done')"
shot 12f-quick-settings
QS="$(python3 -c "
from PIL import Image, ImageStat
im = Image.open('$OUT/12f-quick-settings.png').convert('L')
x, y, w, h = ${X:-0}, ${Y:-0}, ${WIDTH:-0}, ${HEIGHT:-0}
print(int(ImageStat.Stat(im.crop((x + 4, y + h - 10, x + w - 4, y + h - 4))).mean[0]))" 2>/dev/null)"
if [ "${QS:-255}" -le 60 ] 2>/dev/null; then pass "quick settings: dark, as GNOME's" "brightness $QS"
else fail "quick settings: dark, as GNOME's" "brightness '$QS'"; fi
# Leave… at the bottom right instead of Log Out / Restart / Shut Down; it
# opens the Leave dialog (cocon-logout), Escape cancels
vx "xdotool mousemove $(( ${X:-0} + ${WIDTH:-0} - 38 )) $(( ${Y:-0} + ${HEIGHT:-0} - 36 )) click 1" >/dev/null 2>&1
if wait_for 10 vx "xdotool search --onlyvisible --name '^Leave\$'"; then
  sleep 1; shot 12h-power-dialog
  pass "quick settings: Leave… opens the Leave dialog"
else fail "quick settings: Leave… opens the Leave dialog"; fi
check "Leave dialog: the red Shut Down tile is there" \
  python3 - "$OUT/12h-power-dialog.png" <<'PY'
import sys
from PIL import Image, ImageStat
im = Image.open(sys.argv[1]).convert('RGB')
w, h = im.size
# the red Shut Down circle on the dimmed desktop
r = sum(1 for p in im.crop((w // 4, h // 4, w * 3 // 4, h * 3 // 4)).getdata()
        if p[0] > 180 and p[1] < 80 and p[2] < 80)
print('red pixels', r)
sys.exit(0 if r > 1500 else 1)
PY
vx "xdotool key Escape" >/dev/null 2>&1; sleep 1
check "Leave dialog: Escape cancels" vx "! pgrep -x cocon-logout"
# Keyboard layouts (cocon-prefs, keyboard.conf): X switches them with
# Super+Space, the panel names the one in use when there are several
kb_group() { vx "xset -q" 2>/dev/null | grep -q 'Group 2: *on' && echo 2 || echo 1; }
kb_set() { vx "mkdir -p ~/.config/cocon; printf '[keyboard]\nlayouts=$1\nlabels=$2\n' > ~/.config/cocon/keyboard.conf; cocon-prefs --apply" >>"$OUT/run.log" 2>&1; sleep 2; }
kb_label() { python3 - "$OUT/$1.png" "$OUT/$2.png" <<'PY'
import sys
from PIL import Image, ImageChops
a, b = (Image.open(f).convert('L') for f in sys.argv[1:3])
w = a.size[0]
box = (w // 2 + 200, 2, w - 60, 28)      # the panel, right of the clock
sys.exit(0 if ImageChops.difference(a.crop(box), b.crop(box)).point(lambda v: v > 60 and 255).getbbox() else 1)
PY
}
kb_same() { ! kb_label "$@"; }
shot 12j-one-layout
kb_set 'us;in(mal);' 'EN;ML;'; shot 12k-layout-en
check "keyboard layouts: both are loaded" vx "setxkbmap -print | grep -q 'us+in(mal):2'"
check "keyboard layouts: the panel names the one in use" kb_label 12j-one-layout 12k-layout-en
KB="$(kb_group)"; qmp key meta_l+spc; sleep 1; KB="$KB $(kb_group)"; shot 12l-layout-ml
check "keyboard layouts: the name follows" kb_label 12k-layout-en 12l-layout-ml
qmp key meta_l+spc; sleep 1; KB="$KB $(kb_group)"
if [ "$KB" = "1 2 1" ]; then pass "keyboard layouts: Super+Space changes them"; else fail "keyboard layouts: Super+Space changes them" "$KB"; fi
check "keyboard layouts: Super+Space does not open the overview" vx "! xdotool search --onlyvisible --class cocon-dash"
vx "setxkbmap -layout us -variant '' -option ''" >/dev/null 2>&1; sleep 3
check "keyboard layouts: loaded again when another keymap comes" vx "setxkbmap -print | grep -q 'us+in(mal):2'"
kb_set 'us;' 'EN;'; vx "rm -f ~/.config/cocon/keyboard.conf; xprop -root -remove _COCON_XKB_LAYOUTS" >/dev/null 2>&1; sleep 1; shot 12m-one-layout
check "keyboard layouts: one alone, no name in the panel" kb_same 12j-one-layout 12m-one-layout

# Restart while apt installs (logind refuses it then): a dialog waits, the
# action follows by itself, Escape gives it up. --dry-run: no real restart
apt_lock() { vsudo "systemd-run -q --unit gb-lock --collect systemd-inhibit --what=shutdown --mode=block --who=APT --why=test sleep 60" >>"$OUT/run.log" 2>&1; sleep 1; }
apt_unlock() { vsudo "systemctl stop gb-lock" >>"$OUT/run.log" 2>&1; }
restart_try() { vx "(setsid cocon-logout reboot --force --dry-run >/tmp/restart.log 2>&1 </dev/null &)" >/dev/null 2>&1; sleep 3; }
apt_lock; restart_try; shot 12i-restart-waits
check "Restart during an update: a dialog waits" vx "pgrep -x cocon-logout && ! grep -q DRY-RUN /tmp/restart.log && xdotool search --onlyvisible --class cocon-logout"
apt_unlock
check "Restart during an update: follows when it is finished" wait_for 12 vssh "grep -q 'DRY-RUN reboot' /tmp/restart.log"
apt_lock; restart_try; vx "xdotool key Escape" >/dev/null 2>&1; sleep 1; apt_unlock; sleep 4
check "Restart during an update: Escape gives it up" vssh "! pgrep -x cocon-logout && ! grep -q DRY-RUN /tmp/restart.log"
restart_try
check "Restart without an update: at once" vssh "grep -q 'DRY-RUN reboot' /tmp/restart.log"
vx "cocon-ctrl --hide" >/dev/null 2>&1; sleep 1
# the quick settings dropdown is showing: a mapped cocon-ctrl window more
# than 100 px tall (not a helper window)
qs_open() {
  vx 'for w in $(xdotool search --classname cocon-ctrl); do i=$(xwininfo -id $w); grep -q IsViewable <<<"$i" && [ "$(sed -n "s/ *Height: //p" <<<"$i")" -gt 100 ] && exit 0; done; exit 1' >/dev/null 2>&1
}
# the power icon in the top bar's corner opens the Leave dialog too
SW="$(vx 'xdotool getdisplaygeometry' 2>/dev/null | cut -d' ' -f1)"
vx "xdotool mousemove $(( ${SW:-1280} - 18 )) 14 click 1" >/dev/null 2>&1
if wait_for 10 vx "xdotool search --onlyvisible --name '^Leave\$'"; then
  pass "top bar: the power icon in the corner opens the Leave dialog"
else fail "top bar: the power icon in the corner opens the Leave dialog"; fi
shot 12i-corner-leave
vx "xdotool key Escape" >/dev/null 2>&1; sleep 1
if qs_open; then fail "top bar: the corner icon leaves the quick settings closed"
else pass "top bar: the corner icon leaves the quick settings closed"; fi

# a click on the battery itself (its drawing, not the percent) opens the
# quick settings. QEMU has no battery: the panel fakes one
# (COCON_PANEL_TEST_BAT). The battery is found as the columns that change
# between a full and an almost empty one (fill width, red when low).
# start a command as an app of the desktop session: moved into the
# session's cgroup (logind, polkit and the sound server see it as the
# session's own), as the features check does
in_session() {
  vx "rm -f /tmp/ins.pid /tmp/ins.go; setsid sh -c 'echo \$\$ > /tmp/ins.pid; while [ ! -e /tmp/ins.go ]; do sleep 0.2; done; exec $1' >/dev/null 2>&1 < /dev/null &" >/dev/null 2>&1
  wait_for 10 vssh "test -s /tmp/ins.pid" >/dev/null 2>&1
  vsudo "cat /tmp/ins.pid > /sys/fs/cgroup\$(grep -o '/user.slice/.*' /proc/\$(pgrep -u $USER_NAME -x cocon-session | head -1)/cgroup)/cgroup.procs" >>"$OUT/run.log" 2>&1
  vssh "touch /tmp/ins.go"
}
panel_bat() {
  vx "pkill -x cocon-panel" >/dev/null 2>&1; sleep 1
  in_session "env COCON_PANEL_TEST_BAT=$1 cocon-panel"
  sleep 4
}
# same number of digits: the icons beside it stay in place
panel_bat 90; shot bat-90
panel_bat 40; shot bat-40
BX="$(python3 - "$OUT/bat-90.png" "$OUT/bat-40.png" <<'PY'
import sys
from PIL import Image, ImageChops
a, b = (Image.open(f).convert('RGB') for f in sys.argv[1:3])
# changed columns: the battery fill (90 % against 40 %), then the digit
w = a.size[0]
# right of the clock (its minute may change between the two pictures)
x0 = w * 3 // 4
d = ImageChops.difference(a.crop((x0, 4, w, 26)), b.crop((x0, 4, w, 26))).convert('L')
cols = [x for x in range(d.size[0]) if max(d.crop((x, 0, x + 1, d.size[1])).getdata()) > 60]
# the leftmost changed column is inside the battery drawing (the fill
# between 40 % and 90 %)
print(x0 + cols[0] + 2 if cols else '')
PY
)"
if [ -n "$BX" ]; then
  vx "xdotool mousemove $BX 15 click 1" >/dev/null 2>&1; sleep 2
  shot bat-click
  if qs_open; then
    pass "top bar: a click on the battery opens the quick settings" "x=$BX"
  else fail "top bar: a click on the battery opens the quick settings" "x=$BX"; fi
else fail "top bar: a click on the battery opens the quick settings" "battery not found"; fi
# back to a normal panel; the quick settings start again on demand
vx "cocon-ctrl --hide; pkill -x cocon-panel" >/dev/null 2>&1; sleep 1
in_session cocon-panel; sleep 3
# the pointer back to the middle of the screen: left on the top bar, the
# touchpad checks below would tap and scroll on its icons (the volume)
vx "xdotool mousemove $(( ${SW:-1280} / 2 )) 400" >/dev/null 2>&1

# the overview of an empty desktop shows the dimmed wallpaper too, not a
# flat colour (cocon patch 0029)
vx "wmctrl -s 3; sleep 1; cocon-dash --overview" >/dev/null 2>&1; sleep 3
shot 12g-empty-overview
ES="$(python3 -c "
from PIL import Image, ImageStat
im = Image.open('$OUT/12g-empty-overview.png').convert('L')
w, h = im.size
print(round(ImageStat.Stat(im.crop((w // 10, int(h * .45), w * 9 // 10, int(h * .9)))).stddev[0], 1))" 2>/dev/null)"
if python3 -c "import sys; sys.exit(not float('${ES:-0}') > 2.5)"; then pass "the empty overview shows the dimmed wallpaper" "stddev $ES"
else fail "the empty overview shows the dimmed wallpaper" "stddev '$ES'"; fi
vx "cocon-dash --hide; wmctrl -s 0" >/dev/null 2>&1; sleep 1

log "Light mode"
vx "cocon-ctrl --theme light" >>"$OUT/run.log" 2>&1
check "light mode: panel and dock follow the theme" \
  vssh "grep -qx 'style=theme' ~/.config/cocon/panel.conf && grep -qx 'style=theme' ~/.config/cocon/dock.conf"
check "light mode: the light Gooseberry wallpaper is set" \
  vssh "grep -qx 'wallpaper=/usr/share/backgrounds/gooseberry/gooseberry-light.jpg' ~/.config/cocon/files.conf"
sleep 4
mode_shot 12b-light-mode "light mode: light wallpaper, light top bar and dock" 180 255 150 255 130 255

# light -> mixed keeps the GTK theme: the panel and the dock must follow
# their files alone (written by renaming a temporary file over them)
log "Mixed mode from light mode"
vx "cocon-ctrl --theme mixed" >>"$OUT/run.log" 2>&1
sleep 4
mode_shot 12c-mixed-from-light "mixed mode from light mode" 0 70 0 50 0 100

# slim dock as GNOME's dash-to-dock: 32-pixel icons, about 50 pixels wide
DW="$(dock_geo | awk '{print $4}')"
if [ -n "$DW" ] && [ "$DW" -ge 44 ] && [ "$DW" -le 56 ]; then pass "slim dock: 44 to 56 pixels wide" "${DW} px"
else fail "slim dock: 44 to 56 pixels wide" "'$DW'"; fi

# ---------- dark mode and accent (cocon-ctrl, patch 0015) ----------
log "Dark mode"
vx "cocon-ctrl --theme dark" >>"$OUT/run.log" 2>&1
is_xs() { [ "$(xs gtk-theme-name)" = "$1" ]; }
if wait_for 20 is_xs Gooseberry-Dark; then pass "dark mode: GTK theme Gooseberry-Dark"
else fail "dark mode: GTK theme Gooseberry-Dark" "'$(xs gtk-theme-name)'"; fi
if wait_for 15 vx "xprop -root _OB_THEME | grep -q '\"Gooseberry-Dark\"'"; then pass "dark mode: Openbox theme Gooseberry-Dark"
else fail "dark mode: Openbox theme Gooseberry-Dark" "$(vx 'xprop -root _OB_THEME')"; fi
check "dark mode: prefer-dark-theme set" vssh "grep -qx 'gtk-application-prefer-dark-theme=1' ~/.config/gtk-3.0/settings.ini"
check "dark mode: the dark Gooseberry wallpaper is set" \
  vssh "grep -qx 'wallpaper=/usr/share/backgrounds/gooseberry/gooseberry-dark.jpg' ~/.config/cocon/files.conf"
sleep 3
mode_shot 13-dark-mode "dark mode: dark wallpaper, dark top bar and dock" 0 60 0 60 0 100

log "Accent colour"
vx "cocon-ctrl --accent '#3584e4'" >>"$OUT/run.log" 2>&1
if wait_for 20 is_xs Gooseberry-Dark-3584e4; then pass "accent: theme copy Gooseberry-Dark-3584e4 in use"
else fail "accent: theme copy Gooseberry-Dark-3584e4 in use" "'$(xs gtk-theme-name)'"; fi
check "accent: the copy uses the new colour, not the berry" \
  vssh "f=~/.themes/Gooseberry-Dark-3584e4/gtk-3.0/gtk.css; grep -q '#3584e4' \$f && ! grep -q '#2f7432' \$f"
check "accent: the Openbox theme is recoloured too" \
  vssh "grep -q 'menu.items.active.bg.color: #3584e4' ~/.themes/Gooseberry-Dark-3584e4/openbox-3/themerc"
shot 14-dark-blue-accent
vx "cocon-ctrl --accent default" >>"$OUT/run.log" 2>&1
if wait_for 20 is_xs Gooseberry-Dark; then pass "accent: back to the Gooseberry accent"
else fail "accent: back to the Gooseberry accent" "'$(xs gtk-theme-name)'"; fi
check "accent: default removes the accent key" vssh "! grep -q '^accent=' ~/.config/cocon/ctrl.conf 2>/dev/null"

vx "cocon-ctrl --theme mixed" >>"$OUT/run.log" 2>&1
if wait_for 20 is_xs Gooseberry; then pass "mixed mode again: GTK theme Gooseberry"
else fail "mixed mode again: GTK theme Gooseberry" "'$(xs gtk-theme-name)'"; fi
check "mixed mode again: dark panel and dock, dark wallpaper" \
  vssh "grep -qx 'style=dark' ~/.config/cocon/panel.conf && grep -qx 'style=dark' ~/.config/cocon/dock.conf && grep -qx 'wallpaper=/usr/share/backgrounds/gooseberry/gooseberry-dark.jpg' ~/.config/cocon/files.conf"
check "the light wallpaper is kept for light mode" \
  vssh "grep -qx 'wallpaper-light=/usr/share/backgrounds/gooseberry/gooseberry-light.jpg' ~/.config/cocon/files.conf"
sleep 3
mode_shot 12d-mixed-again "mixed mode again" 0 70 0 50 0 100

# ---------- touchpad: virtual multi-touch clickpad (uinput) ----------
log "Virtual touchpad"
vsudo "modprobe uinput; rm -f /tmp/vtp.fifo; nohup python3 /usr/local/lib/gooseberry-tests/vtouchpad.py /tmp/vtp.fifo >/tmp/vtp.log 2>&1 &" >/dev/null 2>&1
TP=""
get_tp() { TP="$(vx "xinput list --id-only 'Gooseberry Virtual Touchpad'" 2>/dev/null | head -1)"; [ -n "$TP" ]; }
if wait_for 20 get_tp; then pass "virtual touchpad seen by X (libinput)" "id $TP"
else fail "virtual touchpad seen by X (libinput)" "$(vssh 'cat /tmp/vtp.log' 2>/dev/null)"; fi
if [ -n "$TP" ]; then
  props="$(vx "xinput list-props $TP")"
  echo "$props" > "$OUT/touchpad-props.txt"
  if grep -q 'libinput Tapping Enabled ([0-9]*):[[:space:]]*1' <<<"$props"; then pass "touchpad: tap to click on by default"
  else fail "touchpad: tap to click on by default"; fi
  if grep -q 'libinput Natural Scrolling Enabled ([0-9]*):[[:space:]]*1' <<<"$props"; then pass "touchpad: natural scrolling on by default"
  else fail "touchpad: natural scrolling on by default"; fi
  # raw XI2 events go to a file (line-buffered); tp_buttons lists the
  # touchpad's button presses (scrolling as 4/5), one per line. The XI1
  # "xinput test" sees no events from libinput devices, and mawk buffers a pipe.
  vx "rm -f /tmp/xit.raw; nohup stdbuf -oL xinput test-xi2 --root >>/tmp/xit.raw 2>&1 &"
  tp_buttons() { vssh "awk '/^EVENT type/{ev=(\$3==15)} /device:/{dev=(\$3==\"($TP)\")} /detail:/{if (ev && dev) print \"button\", \$2}' /tmp/xit.raw"; }
  sleep 1
  vssh "echo tap > /tmp/vtp.fifo"
  if wait_for 10 eval 'tp_buttons | grep -qx "button 1"'; then pass "touchpad: a tap clicks (button 1)"
  else fail "touchpad: a tap clicks (button 1)" "$(tp_buttons | tr '\n' ' ')"; fi
  vssh ": > /tmp/xit.raw; echo 'swipe 2 0 -300' > /tmp/vtp.fifo"
  sleep 3
  if TPB="$(tp_buttons)"; grep -qx "button 5" <<<"$TPB" && ! grep -qx "button 4" <<<"$TPB"; then
    pass "touchpad: two fingers up scroll down (natural scrolling)"
  else fail "touchpad: two fingers up scroll down (natural scrolling)" "$(sort <<<"$TPB" | uniq -c | tr '\n' ' ')"; fi
  vx "pkill -u $USER_NAME -x xinput" >/dev/null 2>&1

  # ---------- touchpad gestures (cocon-gestures, patch 0012) ----------
  log "Touchpad gestures"
  check "cocon-gestures running" vssh "pgrep -u $USER_NAME -x cocon-gestures"
  desk() { vx "xprop -root _NET_CURRENT_DESKTOP" 2>/dev/null | awk '{print $NF}'; }
  swipe() { vssh "echo 'swipe $1 $2 $3' > /tmp/vtp.fifo"; sleep 2; }
  vx "wmctrl -s 0" >/dev/null 2>&1; sleep 1
  ND="$(vx "xprop -root _NET_NUMBER_OF_DESKTOPS" 2>/dev/null | awk '{print $NF}')"
  swipe 3 -400 0
  if [ "$(desk)" = 1 ]; then pass "three fingers left: next desktop" "1 of $ND"
  else fail "three fingers left: next desktop" "desktop $(desk) of $ND"; fi
  shot 16-swipe-next-desktop
  swipe 3 400 0
  if [ "$(desk)" = 0 ]; then pass "three fingers right: previous desktop"
  else fail "three fingers right: previous desktop" "desktop $(desk)"; fi
  swipe 3 400 0
  if [ "$(desk)" = 0 ]; then pass "three fingers right on the first desktop: no wrap-around"
  else fail "three fingers right on the first desktop: no wrap-around" "desktop $(desk)"; fi
  swipe 4 -400 0
  if [ "$(desk)" = 1 ]; then pass "four fingers left: next desktop"
  else fail "four fingers left: next desktop" "desktop $(desk)"; fi
  vx "wmctrl -s 0" >/dev/null 2>&1; sleep 1
  dash_up() { vx "xdotool search --onlyvisible --name '^Cocon Dash$'" >/dev/null 2>&1; }
  swipe 3 0 -300
  if wait_for 5 dash_up; then pass "three fingers up: the dash opens"
  else fail "three fingers up: the dash opens"; fi
  shot 17-swipe-up
  swipe 3 0 300
  if wait_for 5 eval '! dash_up'; then pass "three fingers down: the dash closes"
  else fail "three fingers down: the dash closes"; fi

  # between the overview and the app grid the dash follows the fingers
  # (cocon patch 0049). _COCON_DASH: 1 the overview, 2 the app grid, none
  # when closed. "swipe N DX DY STEPS": 12 ms a step.
  dash_page() { vx "xprop -root _COCON_DASH" 2>/dev/null | awk -F', ' '{print ($2 == "" ? 0 : $2)}'; }
  page_is() { # NAME PAGE
    local p; p="$(dash_page)"
    if [ "$p" = "$2" ]; then pass "$1"; else fail "$1" "page $p, not $2"; fi
  }
  swipe_during() { # DY COMMAND: a slow swipe, COMMAND 0.8 s after its start
    vx "echo 'swipe 3 0 $1 120' > /tmp/vtp.fifo; sleep 0.8; $2; sleep 2" >/dev/null 2>&1
  }
  vx "cocon-dash --overview" >/dev/null 2>&1; sleep 1.5
  shot 17g-follow-overview
  vssh "echo 'swipe 3 0 -300 250' > /tmp/vtp.fifo"; sleep 1.6
  shot 17h-follow-middle; sleep 2.5
  shot 17i-follow-grid
  if r="$(python3 - "$OUT" <<'PY'
import sys
from PIL import Image, ImageChops, ImageStat
a, m, b = [Image.open('%s/%s.png' % (sys.argv[1], n)).convert('L') for n in
           ('17g-follow-overview', '17h-follow-middle', '17i-follow-grid')]
d = [ImageStat.Stat(ImageChops.difference(m, x)).mean[0] for x in (a, b)]
print('differs by %.1f from the overview, %.1f from the grid' % tuple(d))
sys.exit(0 if min(d) > 0.5 else 1)
PY
)"; then pass "follow: during a swipe up the pages are on their way" "$r"
  else fail "follow: during a swipe up the pages are on their way" "$r"; fi
  page_is "follow: three fingers up in the overview: the app grid" 2
  swipe 3 0 "90 120"; page_is "follow: a short slow swipe down goes back to the grid" 2
  swipe 3 0 300; page_is "follow: three fingers down in the grid: the overview" 1
  swipe 3 0 "-90 120"; page_is "follow: a short slow swipe up goes back to the overview" 1
  swipe 3 0 "-110 5"; page_is "follow: a quick flick up finishes" 2
  swipe 3 0 300
  swipe_during -300 "xdotool type term"; page_is "follow: typing during a swipe searches" 2
  swipe 3 0 300; page_is "follow: down from a search: the overview" 1
  swipe_during -300 "xdotool key Escape"; page_is "follow: Escape during a swipe closes" 0

  # left and right in the overview: it stays open and shows the windows of
  # the other desktop (cocon patch 0046). A white Text Editor on desktop 0
  # only: the middle of the screen is bright there, dark on desktop 1.
  mid() { shot "$1"; python3 -c "
from PIL import Image, ImageStat
im = Image.open('$OUT/$1.png').convert('L'); w, h = im.size
print(int(ImageStat.Stat(im.crop((int(w * .42), int(h * .4), int(w * .62), int(h * .65)))).mean[0]))"; }
  ov_is() { # NAME SHOT DESKTOP bright|dark
    local m; m="$(mid "$2" | tail -1)"
    local got="desktop $(desk), brightness $m"
    if dash_up && [ "$(desk)" = "$3" ] &&
       if [ "$4" = bright ]; then [ "$m" -gt 120 ]; else [ "$m" -lt 90 ]; fi; then pass "$1" "$got"
    else fail "$1" "$got, $(dash_up && echo open || echo closed)"; fi
  }
  vx "for w in \$(wmctrl -l | awk '\$2 >= 0 {print \$1}'); do wmctrl -ic \$w; done; (nohup cocon-edit >/dev/null 2>&1 &)" >/dev/null 2>&1
  wait_for 15 vx "xdotool search --onlyvisible --name 'Text Editor'"; sleep 1
  vx "cocon-dash --overview" >/dev/null 2>&1; sleep 2
  ov_is "overview: the window of the first desktop" 17a-overview-desktop-1 0 bright
  swipe 3 -400 0
  ov_is "overview: three fingers left, it stays and shows the next desktop" 17b-overview-desktop-2 1 dark
  swipe 3 400 0
  ov_is "overview: three fingers right, back to the first desktop's window" 17c-overview-back 0 bright
  swipe 3 400 0
  ov_is "overview: three fingers right on the first desktop, nothing changes" 17d-overview-first 0 bright
  # quick swipes: the last desktop counts
  vssh "printf 'swipe 3 -400 0 6\nswipe 3 -400 0 6\nswipe 3 400 0 6\nswipe 3 400 0 6\n' > /tmp/vtp.fifo"; sleep 3
  ov_is "overview: quick swipes there and back" 17e-overview-quick 0 bright
  # the search field's hint stays, steady, while the desktop changes and
  # when the overview opens (cocon patch 0048). The crop starts right of the
  # blinking text cursor.
  steady_hint() { # NAME DIR COMMAND: record the field while COMMAND runs
    python3 "$HERE/record.py" "$QMP_SOCK" "$OUT/$2" 3 12 >/dev/null 2>&1 & local rec=$!
    sleep 0.4; eval "$3"; wait $rec
    local r; if r="$(python3 - "$OUT/$2" <<'PY'
import glob, sys
from PIL import Image, ImageChops, ImageStat
ims = [Image.open(f).convert('L').crop((200, 78, 440, 108)) for f in sorted(glob.glob(sys.argv[1] + '/*.ppm'))]
# text: bright pixels on the dark field. The hint must be there at the end,
# and in every frame from the first one that shows it (before that: the
# windows under an overview that is still opening)
ink = [sum(1 for p in im.getdata() if p > 110) for im in ims]
last = ink[-1]
if not 150 < last < 1500:
    sys.exit('no hint at the end, %d bright pixels' % last)
first = next(i for i, n in enumerate(ink) if abs(n - last) <= last * .1)
rest = ink[first:]
print('%d frames, %d to %d bright pixels' % (len(rest), min(rest), max(rest)))
sys.exit(0 if len(rest) > 5 and all(abs(n - last) <= last * .1 for n in rest) else 1)
PY
)"; then pass "$1" "$r"; else fail "$1" "$r"; fi
    rm -rf "${OUT:?}/$2"
  }
  steady_hint "overview: the search hint stays while the desktop changes" hint-swipe \
    'vssh "echo \"swipe 3 -400 0\" > /tmp/vtp.fifo"'
  vx "cocon-dash --hide; wmctrl -s 0" >/dev/null 2>&1; sleep 1
  steady_hint "overview: the search hint stays after opening" hint-open \
    'vx "cocon-dash --overview" >/dev/null 2>&1'
  # typing still goes to the search, not to a window of that desktop
  swipe 3 -400 0; swipe 3 400 0
  vx "xdotool type --delay 60 terminal" >/dev/null 2>&1; sleep 1.5
  shot 17f-overview-typing
  if vx "[ \"\$(xdotool getactivewindow)\" = \"\$(xdotool search --onlyvisible --name '^Cocon Dash\$')\" ]"; then
    pass "overview: the keyboard focus stays in the dash after a swipe"
  else fail "overview: the keyboard focus stays in the dash after a swipe"; fi
  vx "pkill -x xfce4-terminal; xdotool key Return" >/dev/null 2>&1
  check "overview: typing after a swipe searches the applications" \
    wait_for 15 vx "pgrep -x xfce4-terminal"
  vx "pkill -x xfce4-terminal; pkill -x cocon-edit; cocon-dash --hide" >/dev/null 2>&1; sleep 1

  # the desktop switcher (cocon patch 0055): one dot per desktop at the
  # bottom of the screen for 0.9 s, the current one a pill
  SW="Cocon Desktop Switcher"
  sw_log() { # SHOT COMMAND: run COMMAND, a picture meanwhile; the pop-ups seen go to sw.log
    vx "(for i in \$(seq 22); do xwininfo -root -tree | grep '$SW' || echo none; sleep 0.1; done) > /tmp/sw.log & sleep 0.2; $2; wait" >/dev/null 2>&1 & local job=$!
    sleep 1; shot "$1"; wait $job
    SWLOG="$(vssh "cat /tmp/sw.log" 2>/dev/null)"
  }
  sw_ids() { grep -o '0x[0-9a-f]*' <<<"$SWLOG" | sort -u | wc -l; }
  sw_pill() { # SHOT: the desktop the pill is on (1 is the first), 0 without a pop-up
    python3 - "$OUT/$1.png" "$(grep -m1 -o '[0-9]*x[0-9]*+[^ ]*  *+[0-9]*+[0-9]*' <<<"$SWLOG")" <<'PY'
import re, sys
from PIL import Image
m = re.match(r'(\d+)x(\d+)\S*\s+\+(\d+)\+(\d+)', sys.argv[2])
if not m: print(0); sys.exit()
w, h, x, y = map(int, m.groups())
im = Image.open(sys.argv[1]).convert('RGB')
row = [im.getpixel((x + i, y + h // 2)) for i in range(w)]
on = [i for i, p in enumerate(row) if max(p) - min(p) > 40]
# a pill of 40 pixels in one piece; the dots are 24 apart
print(round((sum(on) / len(on) - 43) / 24) + 1 if 34 <= len(on) <= 44 and on[-1] - on[0] < 44 else 0)
PY
  }
  sw_is() { # NAME SHOT DESKTOP COMMAND: one pop-up with the pill there, gone at the end
    sw_log "$2" "$4"; local p; p="$(sw_pill "$2")"
    local got="pill $p, $(sw_ids) window(s), $(grep -c "$SW" <<<"$SWLOG") of 22 looks, at the end: $(tail -1 <<<"$SWLOG" | cut -c1-40)"
    if [ "$p" = "$3" ] && [ "$(sw_ids)" = 1 ] && [ "$(tail -1 <<<"$SWLOG")" = none ] &&
       [ "$(desk)" = $(($3 - 1)) ]; then pass "$1" "$got"; else fail "$1" "$got, desktop $(desk)"; fi
  }
  vx "cocon-dash --hide; pkill -x cocon-edit; wmctrl -s 0; xdotool mousemove 640 300" >/dev/null 2>&1; sleep 1.5
  shot 17j-switcher-none
  sw_is "desktop switcher: a swipe on the desktop shows it for a moment" 17k-switcher-desktop 2 "echo 'swipe 3 -400 0' > /tmp/vtp.fifo"
  if r="$(python3 - "$OUT/17j-switcher-none.png" "$OUT/17k-switcher-desktop.png" <<'PY'
import sys
from PIL import Image, ImageChops
a, b = [Image.open(f).convert('L') for f in sys.argv[1:]]
w, h = a.size
box = (int(w * .3), int(h * .3), int(w * .7), int(h * .7))
d = ImageChops.difference(a.crop(box), b.crop(box)).getextrema()[1]
print('the middle differs by %d at most' % d)
sys.exit(0 if d < 12 else 1)
PY
)"; then pass "desktop switcher: Openbox's own box does not show" "$r"
  else fail "desktop switcher: Openbox's own box does not show" "$r"; fi
  sw_is "desktop switcher: a key shows it" 17l-switcher-key 3 "xdotool key super+Next"
  sw_is "desktop switcher: quick switches, one pop-up at the last desktop" 17m-switcher-quick 2 \
    "wmctrl -s 0; sleep 0.15; wmctrl -s 3; sleep 0.15; wmctrl -s 1"
  # a real click on the pop-up reaches the window below it
  U="$(vx "wmctrl -s 0; sleep 1.5; (stdbuf -oL xev -geometry 500x300+400+480 -event button > /tmp/xev.log 2>&1 &); sleep 1.5; wmctrl -s 1; sleep 1.5; xdotool mousemove 640 723; wmctrl -s 0; sleep 0.4; xdotool click 1; xdotool search --name '$SW' | wc -l; sleep 0.3; grep -c ButtonPress /tmp/xev.log; pkill -x xev; xdotool mousemove 640 300" 2>/dev/null | tr '\n' ' ')"
  if [ "$U" = "1 1 " ]; then pass "desktop switcher: a click goes through it"
  else fail "desktop switcher: a click goes through it" "pop-ups, clicks below: $U"; fi
  sleep 1.5
  sw_log 17n-switcher-first "echo 'swipe 3 400 0' > /tmp/vtp.fifo"
  if [ "$(sw_ids)" = 0 ] && [ -n "$SWLOG" ]; then pass "desktop switcher: not at the first desktop, where nothing changes"
  else fail "desktop switcher: not at the first desktop, where nothing changes" "$(sw_ids) window(s)"; fi
  vx "cocon-dash --overview" >/dev/null 2>&1; sleep 2
  sw_is "desktop switcher: above the overview after a swipe" 17o-switcher-overview 2 "echo 'swipe 3 -400 0' > /tmp/vtp.fifo"
  if dash_up; then pass "desktop switcher: the overview stays open"; else fail "desktop switcher: the overview stays open"; fi
  # typing at once goes to the search: Return starts the terminal
  vx "pkill -x xfce4-terminal; wmctrl -s 0; sleep 0.4; xdotool type --delay 40 terminal; sleep 1; xdotool key Return" >/dev/null 2>&1
  check "desktop switcher: typing while it shows searches" wait_for 15 vx "pgrep -x xfce4-terminal"
  vx "pkill -x xfce4-terminal" >/dev/null 2>&1
  vx "cocon-dash --hide; wmctrl -s 0" >/dev/null 2>&1; sleep 1
fi
vssh "echo quit > /tmp/vtp.fifo" >/dev/null 2>&1

# ---------- zram ----------
# /proc/swaps: swapon is in /usr/sbin, outside the user's PATH
check "zram swap active (zram-tools)" vssh "grep -q zram /proc/swaps"

# ---------- update notifier ----------
log "Update notifier"
check "update-check timer enabled for the user" vx "systemctl --user is-enabled gooseberry-update-check.timer | grep -qx enabled"
check "update-check timer active" vx "systemctl --user is-active gooseberry-update-check.timer | grep -qx active"
vx "rm -rf ~/.local/state/gooseberry; rm -f /tmp/notify.log; nohup dbus-monitor --session \"interface='org.freedesktop.Notifications',member='Notify'\" >/tmp/notify.log 2>&1 &"
sleep 1
vx "GOOSEBERRY_UPDATES=3 /usr/libexec/gooseberry/update-check" >>"$OUT/run.log" 2>&1
sleep 1; shot 15-update-notification
if wait_for 10 vssh "grep -q '3 packages can be updated' /tmp/notify.log"; then pass "update-check: notification for 3 updates"
else fail "update-check: notification for 3 updates"; fi
vx "GOOSEBERRY_UPDATES=3 /usr/libexec/gooseberry/update-check" >>"$OUT/run.log" 2>&1
sleep 1
check "update-check: the notification opens Software Update (desktop-entry hint)" \
  vssh "grep -A1 '\"desktop-entry\"' /tmp/notify.log | grep -q 'gooseberry-software-update'"
check "update-check: the panel opens it (x-cocon-open-entry hint)" vssh "grep -q 'x-cocon-open-entry' /tmp/notify.log"
check "update-check: nothing stays running for the notification" vx "! pgrep -f '[u]pdate-check --notify'"
check "the panel announces x-cocon-open-entry" \
  vx "gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications --method org.freedesktop.Notifications.GetCapabilities | grep -q x-cocon-open-entry"
check "Software Update is in the app menu" \
  vssh "desktop-file-validate /usr/share/applications/gooseberry-software-update.desktop"
if [ "$(vssh "grep -c 'packages can be updated' /tmp/notify.log")" = 1 ]; then pass "update-check: the same count is not told twice"
else fail "update-check: the same count is not told twice"; fi
# a click on the popup opens Software Update (patch 0044 of cocon-panel)
vx "rm -rf ~/.local/state/gooseberry; GOOSEBERRY_UPDATES=4 /usr/libexec/gooseberry/update-check" >>"$OUT/run.log" 2>&1
sleep 1
vx "xdotool mousemove $((ROOT_W - 300)) 60 click 1" >/dev/null 2>&1
if wait_for 10 vx "xdotool search --onlyvisible --name '^Software Update\$'"; then
  pass "a click on the update notification opens Software Update"
else fail "a click on the update notification opens Software Update"; fi
shot 15-software-update
vx "wmctrl -c 'Software Update'; xdotool mousemove 640 400" >/dev/null 2>&1; sleep 1
check "update-check service runs with the real apt count" \
  vx "systemctl --user start gooseberry-update-check.service && [ \"\$(systemctl --user show -p Result --value gooseberry-update-check.service)\" = success ]"

# ---------- updates reach the user ----------
# The real path, without GOOSEBERRY_UPDATES: apt-daily.timer refreshes the
# lists (20gooseberry-periodic), the notifier counts the upgrade, Software
# Update installs it.
log "Updates from a repository"
# apt's own timers (apt-daily, unattended-upgrades) may hold the dpkg lock
# right now: the probe and keyring steps call dpkg directly, so wait
# (brackets: the pattern must not match the ssh shell running pgrep; the
# unattended-upgrade-shutdown helper runs all the time and is not a job)
wait_for 600 vssh "! pgrep -f '[a]pt.systemd.daily|[b]in/unattended-upgrade( |\$)' >/dev/null" ||
  log "apt background job still running after 10 minutes"
check "package lists refreshed daily (APT::Periodic::Update-Package-Lists 1)" \
  vssh "apt-config dump | grep -qx 'APT::Periodic::Update-Package-Lists \"1\";'"
check "the Gooseberry key belongs to gooseberry-archive-keyring" \
  vssh "dpkg -S /usr/share/keyrings/gooseberry-archive-keyring.asc | grep -q '^gooseberry-archive-keyring:'"
if [ -z "${APT_REPO:-}" ] || [ "${APT_REPO%/}" = https://gooseberryos.org/apt ] || [ "${APT_REPO%/}" = https://gooseberryos.github.io/apt ]; then
  check "the Gooseberry apt source is the packaged one" \
    vssh "cmp -s /usr/lib/gooseberry/gooseberry.sources /etc/apt/sources.list.d/gooseberry.sources"
else
  check "a source pointing at another repository is kept ($APT_REPO)" \
    vssh "grep -qF '$APT_REPO' /etc/apt/sources.list.d/gooseberry.sources"
fi
# Software Update lists what waits and installs what is ticked. Version 1
# of four probe packages is installed, a local repository serves version 2;
# gb-probe-app 2 needs gb-probe-lib 2 and the new gb-probe-new.
vssh 'cat > /tmp/probe-repo.sh' <<'EOF2'
set -e
P=/var/tmp/gb-probe
rm -rf $P; mkdir -p $P/repo
pkg() { # NAME VERSION [DEPENDS]
  mkdir -p $P/$1-$2/DEBIAN
  { printf 'Package: %s\nVersion: %s\nArchitecture: all\n' $1 $2
    [ -z "${3:-}" ] || echo "Depends: $3"
    printf 'Maintainer: Gooseberry tests <tests@localhost>\nDescription: update path test %s\n' $1; } > $P/$1-$2/DEBIAN/control
  dpkg-deb -b $P/$1-$2 $P/$1_$2.deb >/dev/null
}
for v in 1 2; do pkg gb-probe-one $v; pkg gb-probe-two $v; pkg gb-probe-lib $v; done
pkg gb-probe-new 2
pkg gb-probe-app 1 gb-probe-lib
pkg gb-probe-app 2 "gb-probe-lib (>= 2), gb-probe-new"
dpkg -i $P/*_1.deb >/dev/null
apt-mark auto gb-probe-one gb-probe-lib >/dev/null
apt-mark manual gb-probe-two gb-probe-app >/dev/null
cp $P/*_2.deb $P/repo/
cd $P/repo
for f in *.deb; do dpkg-deb -f $f; echo "Filename: ./$f"; echo "Size: $(stat -c%s $f)"
  echo "SHA256: $(sha256sum $f | cut -d' ' -f1)"; echo; done > Packages
{ echo "Date: $(date -Ru)"; echo "SHA256:"; echo " $(sha256sum Packages | cut -d' ' -f1) $(stat -c%s Packages) Packages"; } > Release
printf 'Types: deb\nURIs: file:%s/repo\nSuites: ./\nTrusted: yes\n' $P > /etc/apt/sources.list.d/gb-probe.sources
# as if a day had passed since the last refresh
rm -f /var/lib/apt/periodic/update-stamp
EOF2
SU=/usr/libexec/gooseberry/software-update
pv() { vssh "dpkg-query -W -f '\${Version}' $1 2>/dev/null"; }
probes() { echo "one $(pv gb-probe-one), two $(pv gb-probe-two), app $(pv gb-probe-app), lib $(pv gb-probe-lib), new $(pv gb-probe-new)"; }
su_log() { vssh "cat /tmp/su.log 2>/dev/null"; }
# apart from the command that starts it: pkill -f would match that too
su_stop() { vssh "pkill -f '[g]ooseberry/software-update'"; sleep 0.5; }
su_open() { # OPTIONS: a new window, its messages in /tmp/su.log
  su_stop
  vx "rm -f /tmp/su.log; (nohup systemd-run --user --scope --quiet $SU --debug $* >/dev/null 2>/tmp/su.log </dev/null &)" >/dev/null 2>&1
  wait_for 20 eval 'su_log | grep -qE "selected|up to date"'; sleep 1
}
su_card() { vx "xdotool search --onlyvisible --classname cocon-polkit" >/dev/null 2>&1; }
su_update() { vx "xdotool search --onlyvisible --name '^Software Update\$' windowactivate --sync; xdotool key alt+u" >/dev/null 2>&1; }
su_windows() { vx "xdotool search --onlyvisible --name '^Software Update\$' | wc -l" 2>/dev/null; }
is_eq() { if [ "$2" = "$3" ]; then pass "$1" "$2"; else fail "$1" "got: $2; want: $3"; fi; }
if vsudo "sh /tmp/probe-repo.sh" >>"$OUT/run.log" 2>&1; then
  vsudo "systemctl start apt-daily.service" >>"$OUT/run.log" 2>&1
  check "apt-daily.service refreshes the lists: the new version is seen" \
    vssh "apt-cache policy gb-probe-one | grep -q 'Candidate: 2'"
  vx "rm -rf ~/.local/state/gooseberry"
  inst() { vssh "LC_ALL=C apt-get -s -o Debug::NoLocking=1 --with-new-pkgs upgrade 2>/dev/null | grep -c '^Inst [^ ]* \\['"; }
  n=$(inst)
  vx "/usr/libexec/gooseberry/update-check" >>"$OUT/run.log" 2>&1
  if wait_for 10 vssh "grep -qF '$n packages can be updated' /tmp/notify.log"; then pass "update-check with the real apt count: \"$n packages can be updated\""
  else fail "update-check with the real apt count: \"$n packages can be updated\""; fi

  su_stop
  # gio, not gtk-launch: that one is not on a system installed from the ISO
  vx "gio launch /usr/share/applications/gooseberry-software-update.desktop >/dev/null 2>&1 </dev/null" >/dev/null 2>&1
  wait_for 20 eval '[ "$(su_windows)" -ge 1 ]'
  vx "gio launch /usr/share/applications/gooseberry-software-update.desktop >/dev/null 2>&1 </dev/null" >/dev/null 2>&1; sleep 3
  is_eq "Software Update: launched twice, one window" "$(su_windows)" 1
  shot 15b-software-update-all
  # everything but gb-probe-two; gb-probe-lib unticked, but needed by the app
  su_open --skip gb-probe-two --skip gb-probe-lib
  shot 15c-software-update-chosen
  L="$(su_log)"
  is_eq "Software Update lists as many updates as the notification says" "$(grep -c ' available ' <<<"$L")" "$n"
  check "Software Update shows the installed and the new version" grep -q 'available gb-probe-one 1 2 ' <<<"$L"
  if grep 'selected' <<<"$L" | tail -1 | grep -qE 'also .*gb-probe-lib.*gb-probe-new'; then pass "Software Update names what the selection needs"
  else fail "Software Update names what the selection needs" "$(grep selected <<<"$L")"; fi
  if su_card; then fail "Software Update: no password for the list"; else pass "Software Update: no password for the list"; fi

  marks="$(vssh 'apt-mark showauto gb-probe-one gb-probe-two gb-probe-app gb-probe-lib' | tr '\n' ' ')"
  su_update
  if wait_for 15 su_card; then pass "Update asks for the password"; else fail "Update asks for the password"; fi
  sleep 1; shot 15d-software-update-password
  qmp key esc
  wait_for 15 eval 'su_log | grep -q "finished 126"'
  is_eq "Software Update: a cancelled password changes nothing" "$(probes)" "one 1, two 1, app 1, lib 1, new "
  sleep 2; su_update; wait_for 15 su_card; sleep 1
  qmp type "$USER_PASS\\n"
  sleep 1.5; shot 15e-software-update-running
  vx "wmctrl -c 'Software Update'" >/dev/null 2>&1    # refused while it installs
  wait_for 300 eval 'su_log | grep -q "finished 0"'; sleep 3
  shot 15f-software-update-done
  is_eq "Software Update installs what is ticked and what that needs, not the rest" "$(probes)" "one 2, two 1, app 2, lib 2, new 2"
  is_eq "Software Update cannot be closed while it installs" "$(su_windows)" 1
  is_eq "Software Update keeps the automatic marks" \
    "$(vssh 'apt-mark showauto gb-probe-one gb-probe-two gb-probe-app gb-probe-lib' | tr '\n' ' ')" "$marks"
  is_eq "a package left out is still offered" "$(inst)" 1
  before="$(vssh "grep -c 'can be updated' /tmp/notify.log")"
  vx "/usr/libexec/gooseberry/update-check" >>"$OUT/run.log" 2>&1; sleep 1
  is_eq "a package left out is not notified again" "$(vssh "grep -c 'can be updated' /tmp/notify.log")" "$before"

  UH=/usr/libexec/gooseberry/update-helper
  helper_refuses() { ! vsudo "$UH install $1" >/tmp/uh.$$ 2>&1 && grep -q "^error .*$2" /tmp/uh.$$; }
  check "update-helper refuses a package without an update" helper_refuses bash "not an available update"
  check "update-helper refuses an unknown package" helper_refuses no-such-package "not an available update"
  check "update-helper refuses an option" helper_refuses "--reinstall gb-probe-two" "not a package name"
  rm -f /tmp/uh.$$
  is_eq "update-helper changed nothing when it refused" "$(pv gb-probe-two)" 1

  # ticked in a new window; the password may still be remembered
  su_open; su_update; sleep 3
  if su_card; then qmp type "$USER_PASS\\n"; fi
  wait_for 120 eval 'su_log | grep -q "up to date"'; sleep 1
  shot 15g-software-update-none
  is_eq "Software Update: the rest installs next time" "$(pv gb-probe-two), $(inst) left" "2, 0 left"
  check "Software Update says the system is up to date" grep -q "up to date" <<<"$(su_log)"
  vx "wmctrl -c 'Software Update'" >/dev/null 2>&1; sleep 1.5
  check "Software Update: nothing stays running after closing" vssh "! pgrep -f '[g]ooseberry/software-update'"
else fail "probe repository set up (see run.log)"; fi
vsudo "dpkg -P gb-probe-app gb-probe-one gb-probe-two gb-probe-lib gb-probe-new; rm -rf /var/tmp/gb-probe /etc/apt/sources.list.d/gb-probe.sources; apt-get -qq update" >>"$OUT/run.log" 2>&1

# ---------- security updates on their own (gooseberry 0.6.10) ----------
# A local repository that calls itself Debian-Security and another one:
# the daily unit installs from the first only.
log "Automatic security updates"
check "unattended-upgrades: no process waits in memory" vssh "! pgrep -f '[u]nattended-upgrade-shutdown'"
check "unattended-upgrades: its shutdown unit is active" vssh "systemctl is-active -q unattended-upgrades"
is_eq "automatic updates: Debian security only" \
  "$(vssh "apt-config dump | sed -n 's/^Unattended-Upgrade::Origins-Pattern:: //p'")" \
  '"origin=Debian,codename=${distro_codename}-security,label=Debian-Security";'
vssh 'cat > /tmp/gb-sec.sh' <<'EOF2'
set -e
mk() { d=$(mktemp -d); mkdir $d/DEBIAN
  printf 'Package: %s\nVersion: %s\nArchitecture: all\nMaintainer: t <t@localhost>\nDescription: probe\n' $2 $3 > $d/DEBIAN/control
  [ -z "$4" ] || { printf '#!/bin/sh\n%s\n' "$4" > $d/DEBIAN/postinst; chmod 755 $d/DEBIAN/postinst; }
  chmod 755 $d; dpkg-deb -b --root-owner-group $d $1/$2_$3_all.deb >/dev/null; rm -r $d; }
rel() { cd $1; : > Packages
  for f in *.deb; do { dpkg-deb -f $f; echo "Filename: ./$f"; echo "Size: $(stat -c %s $f)"; echo "SHA256: $(sha256sum $f | cut -d' ' -f1)"; echo; } >> Packages; done
  printf 'Origin: %s\nLabel: %s\nSuite: %s\nCodename: %s\nDate: %s\nSHA256:\n %s %s Packages\n' $2 $3 $4 $4 "$(LC_ALL=C date -Ru)" $(sha256sum Packages | cut -d' ' -f1) $(stat -c %s Packages) > Release; }
rm -rf /var/tmp/gb-sec; mkdir -p /var/tmp/gb-sec/old /var/tmp/gb-sec/sec /var/tmp/gb-sec/oth; cd /var/tmp/gb-sec
mk old gb-sec-probe 1 ''; mk old gb-oth-probe 1 ''; mk oth gb-oth-probe 2 ''
mk sec gb-sec-probe 2 'systemd-inhibit --list --no-pager > /var/tmp/gb-sec/inhibit; sleep 3'
dpkg -i old/*.deb >/dev/null
(rel /var/tmp/gb-sec/sec Debian Debian-Security trixie-security); (rel /var/tmp/gb-sec/oth Other Other other)
printf 'deb [trusted=yes] file:/var/tmp/gb-sec/%s ./\n' sec oth > /etc/apt/sources.list.d/gb-sec.list
apt-get -qq update
EOF2
sec_run() { vsudo "rm -f /var/lib/apt/periodic/upgrade-stamp /var/lib/apt/periodic/unattended-upgrades-stamp; systemctl start apt-daily-upgrade.service" >>"$OUT/run.log" 2>&1; }
# the other package first: dpkg-query sorts by name
sec_v() { vssh "dpkg-query -W -f '\${Version} ' gb-sec-probe gb-oth-probe"; }
if vsudo "sh /tmp/gb-sec.sh" >>"$OUT/run.log" 2>&1; then
  vsudo "/usr/libexec/gooseberry/update-helper security off" >>"$OUT/run.log" 2>&1; sec_run
  is_eq "automatic updates: switched off, nothing is installed" "$(sec_v)" "1 1 "
  vsudo "/usr/libexec/gooseberry/update-helper security on" >>"$OUT/run.log" 2>&1; sec_run
  is_eq "automatic updates: the security update is installed, the other one waits" "$(sec_v)" "1 2 "
  check "automatic updates: a restart is not refused meanwhile" \
    vssh "[ -s /var/tmp/gb-sec/inhibit ] && ! grep -i shutdown /var/tmp/gb-sec/inhibit | grep -q block"
else fail "security probe repository set up (see run.log)"; fi
vsudo "dpkg -P gb-sec-probe gb-oth-probe; rm -rf /var/tmp/gb-sec /etc/apt/sources.list.d/gb-sec.list; apt-get -qq update" >>"$OUT/run.log" 2>&1
check "update-helper security: only on or off" vsudo "! /usr/libexec/gooseberry/update-helper security maybe >/dev/null 2>&1"
# the switch in the window, with the password (the window is measured with
# its shadow, 24 pixels at the right and 27 below)
vx "(setsid systemd-run --user --scope -q /usr/libexec/gooseberry/software-update --debug >/tmp/su-auto.log 2>&1 </dev/null &)" >/dev/null 2>&1
SUW=""; for _ in $(seq 10); do SUW="$(vx "xdotool search --onlyvisible --name '^Software Update\$' | tail -1" 2>/dev/null)"; [ -n "$SUW" ] && break; sleep 1; done
sleep 3; shot 15h-security-switch
vx "eval \$(xdotool getwindowgeometry --shell $SUW); xdotool mousemove \$((X + WIDTH - 67)) \$((Y + HEIGHT - 65)) click 1" >/dev/null 2>&1; sleep 2
if su_card; then qmp type "$USER_PASS\\n"; fi
if wait_for 15 vssh "[ -e /etc/apt/apt.conf.d/52gooseberry-security-off ]"; then pass "Software Update: the switch turns automatic security updates off"
else fail "Software Update: the switch turns automatic security updates off" "$(vssh 'tail -1 /tmp/su-auto.log')"; fi
vx "wmctrl -c 'Software Update'" >/dev/null 2>&1
vsudo "/usr/libexec/gooseberry/update-helper security on" >/dev/null 2>&1
# a new kernel: told once
vsudo "touch /run/reboot-required" >/dev/null 2>&1
rs() { vx "GOOSEBERRY_UPDATES=0 sh -x /usr/libexec/gooseberry/update-check 2>&1 | grep -c 'Restart to finish'" 2>/dev/null; }
is_eq "a needed restart is told once" "$(rs) $(rs)" "1 0"
vsudo "rm -f /run/reboot-required" >/dev/null 2>&1

# gooseberry-archive-keyring and a source written by hand (home page steps,
# 0.5.x images): taken over without a prompt; one for another repository
# is kept; removing the package takes the source away with its key.
KR_DEB=$(ls -t "$(dirname "$HERE")"/gooseberry-desktop/dist/gooseberry-archive-keyring_*_all.deb 2>/dev/null | head -1)
[ -n "$KR_DEB" ] && [ -z "${APT_REPO:-}" ] &&
  scp "${SSH_OPTS[@]/-p/-P}" "$KR_DEB" "$USER_NAME@127.0.0.1:/var/tmp/gooseberry-archive-keyring.deb" >/dev/null 2>&1
vssh 'cat > /tmp/keyring-roundtrip.sh' <<'EOF2'
set -e
deb=/var/tmp/gooseberry-archive-keyring.deb
src=/etc/apt/sources.list.d/gooseberry.sources
[ -f "$deb" ] || (cd /var/tmp && apt-get download gooseberry-archive-keyring >/dev/null 2>&1 && mv gooseberry-archive-keyring_*.deb "$deb")
# put the package and its source back however the script ends
restore() {
  dpkg-query -W -f '${db:Status-Status}' gooseberry-archive-keyring 2>/dev/null | grep -qx installed ||
    dpkg -i "$deb" >/dev/null 2>&1
  cp /usr/lib/gooseberry/gooseberry.sources $src
}
trap restore EXIT
dpkg -r --force-depends gooseberry-archive-keyring >/dev/null 2>&1
[ ! -e $src ] || { echo "source left behind"; exit 1; }
# the home page steps of 0.6.0 and older (the old address): moved to gooseberryos.org
printf '%s\n' 'Types: deb' 'URIs: https://gooseberryos.github.io/apt' 'Suites: trixie' 'Components: main' \
  'Signed-By: /usr/share/keyrings/gooseberry-archive-keyring.asc' > $src
dpkg -i "$deb" </dev/null >/dev/null 2>&1
cmp -s /usr/lib/gooseberry/gooseberry.sources $src || { echo "hand-written source not taken over"; exit 1; }
grep -qx 'URIs: https://gooseberryos.org/apt' $src || { echo "source not moved to gooseberryos.org"; exit 1; }
# a mirror
sed -i 's#https://gooseberryos.org/apt#https://mirror.example/gooseberry#' $src
dpkg -i "$deb" </dev/null >/dev/null 2>&1
grep -q mirror.example $src || { echo "mirror source replaced"; exit 1; }
EOF2
check "gooseberry-archive-keyring: source removed with the key, hand-written one taken over, mirror kept" \
  vsudo "sh /tmp/keyring-roundtrip.sh"
check "apt update clean after the keyring checks" vsudo "! apt-get update 2>&1 | grep -qE '^(W|E):'"
vx "pkill -u $USER_NAME -x dbus-monitor" >/dev/null 2>&1

# ---------- Wi-Fi (cocon patch 0022, NetworkManager) ----------
# Two virtual radios (mac80211_hwsim): wlan0 for NetworkManager, wlan1 an
# access point (hostapd, WPA2) with DHCP (dnsmasq). The network is joined
# from the quick settings, as a user does: Networks…, the row, the password.
log "Wi-Fi"
WIFI_SSID="Gooseberry Test"; WIFI_PSK="berry-secret-42"
vsudo "modprobe mac80211_hwsim radios=3" >>"$OUT/run.log" 2>&1
wait_for 20 vssh "nmcli -t -f DEVICE device | grep -qx wlan1"
# released by NetworkManager, wlan1 is taken down by wpa_supplicant a
# moment later: hostapd starts after that
vsudo "nmcli device set wlan1 managed no; sleep 3
printf 'interface=wlan1\ndriver=nl80211\nssid=$WIFI_SSID\nhw_mode=g\nchannel=1\nwpa=2\nwpa_key_mgmt=WPA-PSK\nrsn_pairwise=CCMP\nwpa_passphrase=$WIFI_PSK\n' > /tmp/ap.conf
hostapd -B /tmp/ap.conf >/tmp/ap.log 2>&1
ip addr add 192.168.51.1/24 dev wlan1
dnsmasq --conf-file=/dev/null --bind-interfaces --interface=wlan1 --except-interface=lo --port=0 --dhcp-range=192.168.51.10,192.168.51.50,1h --pid-file=/tmp/dnsmasq.pid" >>"$OUT/run.log" 2>&1
check "NetworkManager manages the Wi-Fi radio" vssh "nmcli -t -f DEVICE,TYPE device | grep -qx wlan0:wifi"
vssh "cat /tmp/ap.log" >>"$OUT/run.log" 2>&1
# scans are asked as root (ssh is no desktop session for polkit); one
# asked too soon after another is refused: ask, then read the list
check "the access point is in range" \
  wait_for 60 vsudo "nmcli device wifi rescan ifname wlan0 >/dev/null 2>&1; sleep 3; nmcli -t -f SSID device wifi list --rescan no | grep -qx '$WIFI_SSID'"
vx "cocon-ctrl --show" >/dev/null 2>&1; sleep 2
# the quick settings window: Networks… and the switch are at fixed places
# from its top right corner, the first network row from its top left
eval "$(vx 'for w in $(xdotool search --classname cocon-ctrl); do xwininfo -id $w | grep -q IsViewable && { xdotool getwindowgeometry --shell $w; break; }; done')"
CX=${X:-0}; CY=${Y:-0}; CW=${WIDTH:-384}
# Networks… and the switch are at fixed places from the window's top
# right corner, the first network row from its top left
QS_PILL_Y=${QS_PILL_Y:-33}; QS_TOGGLE_X=${QS_TOGGLE_X:-$((CW - 42))}; QS_ARROW_X=${QS_ARROW_X:-$((CW - 123))}
QS_NET_ROW_Y=${QS_NET_ROW_Y:-84}
vx "xdotool mousemove $((CX + QS_ARROW_X)) $((CY + QS_PILL_Y)) click 1" >/dev/null 2>&1; sleep 4
shot 18-wifi-networks
vx "xdotool mousemove $((CX + 112)) $((CY + QS_NET_ROW_Y)) click 1" >/dev/null 2>&1; sleep 1
# the password, looked for in every command line while nmcli joins: the
# pattern comes from a file, so no command line of the search holds it
vssh "printf '%s%s' '${WIFI_PSK:0:6}' '${WIFI_PSK:6}' > /tmp/psk.pat"
vx "xdotool type --delay 30 '$WIFI_PSK'; xdotool key Return" >/dev/null 2>&1
LEAK=0; NMCLI_SEEN=0
for i in $(seq 8); do
  r=$(vssh 'pgrep -x nmcli >/dev/null && echo nmcli; for f in /proc/[0-9]*/cmdline; do tr "\0" " " < $f 2>/dev/null; echo; done | grep -cFf /tmp/psk.pat')
  case "$r" in nmcli*) NMCLI_SEEN=1;; esac
  [ "${r##*$'\n'}" != 0 ] && LEAK=1
  sleep 0.2
done
if wait_for 40 vssh "nmcli -t -f DEVICE,STATE,CONNECTION device | grep -qx 'wlan0:connected:$WIFI_SSID'"; then
  pass "Wi-Fi: WPA2 network joined from the quick settings"
else fail "Wi-Fi: WPA2 network joined from the quick settings" "$(vssh 'nmcli -t -f DEVICE,STATE,CONNECTION device | grep ^wlan0:')"; fi
shot 19-wifi-connected
if [ "$LEAK" = 0 ] && [ "$NMCLI_SEEN" = 1 ]; then pass "Wi-Fi: the password is in no command line (nmcli seen at work)"
else fail "Wi-Fi: the password is in no command line (nmcli seen at work)" "leak=$LEAK nmcli=$NMCLI_SEEN"; fi
check "Wi-Fi: the connection is saved, readable by root only" \
  vsudo "[ \"\$(stat -c %a:%U '/etc/NetworkManager/system-connections/$WIFI_SSID.nmconnection')\" = 600:root ]"
check "Wi-Fi: NetworkManager reports the network in use and its signal (what the row shows)" \
  vx "xdotool search --classname cocon-ctrl >/dev/null && nmcli -t -f ACTIVE,SSID,SIGNAL device wifi list --rescan no | grep -q '^yes:$WIFI_SSID:'"
vx "xdotool mousemove $((CX + QS_TOGGLE_X)) $((CY + QS_PILL_Y)) click 1" >/dev/null 2>&1
# one click each way, no second try: the switch lost some (cocon patch 0054)
check "Wi-Fi: the switch turns the radio off" wait_for 10 vssh "nmcli radio wifi | grep -qx disabled"
vx "xdotool mousemove $((CX + QS_TOGGLE_X)) $((CY + QS_PILL_Y)) click 1" >/dev/null 2>&1
check "Wi-Fi: on again, the saved network is joined without a password" \
  wait_for 40 vssh "nmcli -t -f DEVICE,STATE,CONNECTION device | grep -qx 'wlan0:connected:$WIFI_SSID'"
vx "cocon-ctrl --hide" >/dev/null 2>&1

# ---------- hidden Wi-Fi network (cocon patch 0027) ----------
# A third radio, wlan2, is an access point that does not send its name;
# it is joined from the quick settings: Networks…, Hidden Network…, its
# name and password.
log "Hidden Wi-Fi network"
HID_SSID="Gooseberry Hidden"; HID_PSK="hidden-berry-77"
vsudo "nmcli device set wlan2 managed no; sleep 3
printf 'interface=wlan2\ndriver=nl80211\nssid=$HID_SSID\nignore_broadcast_ssid=1\nhw_mode=g\nchannel=6\nwpa=2\nwpa_key_mgmt=WPA-PSK\nrsn_pairwise=CCMP\nwpa_passphrase=$HID_PSK\n' > /tmp/ap2.conf
hostapd -B /tmp/ap2.conf >/tmp/ap2.log 2>&1
ip addr add 192.168.52.1/24 dev wlan2
dnsmasq --conf-file=/dev/null --bind-interfaces --interface=wlan2 --except-interface=lo --port=0 --dhcp-range=192.168.52.10,192.168.52.50,1h --pid-file=/tmp/dnsmasq2.pid" >>"$OUT/run.log" 2>&1
check "the hidden network is not listed by name" \
  vsudo "nmcli device wifi rescan ifname wlan0 >/dev/null 2>&1; sleep 4; ! nmcli -t -f SSID device wifi list --rescan no | grep -qx '$HID_SSID'"
vx "cocon-ctrl --show" >/dev/null 2>&1; sleep 2
eval "$(vx 'for w in $(xdotool search --classname cocon-ctrl); do xwininfo -id $w | grep -q IsViewable && { xdotool getwindowgeometry --shell $w; break; }; done')"
CX=${X:-0}; CY=${Y:-0}; CW=${WIDTH:-384}
vx "xdotool mousemove $((CX + QS_ARROW_X)) $((CY + QS_PILL_Y)) click 1" >/dev/null 2>&1; sleep 4
shot 19b-networks-footer
# Hidden Network…: the left button under the network rows (one row: the
# network in use)
vx "xdotool mousemove $((CX + 70)) $((CY + ${HIDDEN_BTN_DY:-122})) click 1" >/dev/null 2>&1; sleep 1
shot 19c-hidden-network-row
vx "xdotool type --delay 30 '$HID_SSID'; xdotool key Tab; xdotool type --delay 30 '$HID_PSK'; xdotool key Return" >/dev/null 2>&1
if wait_for 50 vssh "nmcli -t -f DEVICE,STATE,CONNECTION device | grep -qx 'wlan0:connected:$HID_SSID'"; then
  pass "Wi-Fi: hidden network joined from the quick settings"
else fail "Wi-Fi: hidden network joined from the quick settings" "$(vssh 'nmcli -t -f DEVICE,STATE,CONNECTION device | grep ^wlan0:; nmcli -t -f NAME connection show' | tr '\n' ' ')"; shot 19e-hidden-failed; fi
check "Wi-Fi: the hidden connection is saved as hidden" \
  vsudo "grep -qx hidden=true '/etc/NetworkManager/system-connections/$HID_SSID.nmconnection'"
shot 19d-hidden-connected
vx "cocon-ctrl --hide" >/dev/null 2>&1

# ---------- panel: network icon follows NetworkManager (patch 0027) ----------
log "Panel network icon"
eval "$(vx 'for w in $(xdotool search --classname cocon-panel); do xwininfo -id $w | grep -q IsViewable && { xdotool getwindowgeometry --shell $w; break; }; done')"
PX=${X:-0}; PY=${Y:-0}; PW=${WIDTH:-1280}; PH=${HEIGHT:-32}
status_crop() { convert "$OUT/$1.png" -crop "220x${PH}+$((PX + PW - 220))+$PY" +repage "$OUT/$1-status.png" 2>/dev/null; }
shot 20a-panel-online; status_crop 20a-panel-online
# off and back on in one detached command: on an installed system
# NetworkManager also runs the wired link the test ssh goes through
vsudo "nohup sh -c 'nmcli networking off; sleep 8; nmcli networking on' >/dev/null 2>&1 &" >/dev/null 2>&1; sleep 5
shot 20b-panel-airplane; status_crop 20b-panel-airplane
wait_for 60 vssh true
D=$(compare -metric AE -fuzz 10% "$OUT/20a-panel-online-status.png" "$OUT/20b-panel-airplane-status.png" null: 2>&1 | cut -d' ' -f1)
if [ "${D%.*}" -gt 20 ] 2>/dev/null; then pass "panel icon changes when networking is off (airplane mode)" "$D pixels"
else fail "panel icon changes when networking is off (airplane mode)" "$D pixels"; fi
wait_for 40 vssh "nmcli -t -f DEVICE,STATE device | grep -q '^wlan0:connected'" >/dev/null 2>&1

# ---------- sound: PipeWire and the panel volume ----------
log "Sound"
check "PipeWire is the sound server (pactl)" wait_for 20 vx "pactl info | grep -q 'Server Name: PulseAudio (on PipeWire'"
check "a sound card in the VM (intel-hda)" vx "pactl list short sinks | grep -q alsa_output"
vx "pactl set-sink-volume @DEFAULT_SINK@ 40%" >/dev/null 2>&1; sleep 1
vol() { vx "pactl get-sink-volume @DEFAULT_SINK@ | grep -o '[0-9]*%' | head -1 | tr -d %"; }
V0=$(vol)
vx "xdotool mousemove $((PX + PW - 60)) $((PY + PH / 2)) click 4 sleep 0.3 click 4 sleep 0.3 click 4" >/dev/null 2>&1; sleep 2
V1=$(vol)
if [ -n "$V0" ] && [ -n "$V1" ] && [ "$V1" -gt "$V0" ]; then pass "scrolling on the panel status raises the volume" "$V0% -> $V1%"
else fail "scrolling on the panel status raises the volume" "$V0% -> $V1%"; fi
# the laptop volume keys (Openbox runs /usr/libexec/gooseberry/keys)
vx "xdotool key XF86AudioLowerVolume" >/dev/null 2>&1; sleep 1; V2=$(vol)
vx "xdotool key XF86AudioRaiseVolume XF86AudioRaiseVolume" >/dev/null 2>&1; sleep 1; V3=$(vol)
if [ -n "$V2" ] && [ -n "$V3" ] && [ "$V2" -lt "$V1" ] && [ "$V3" -gt "$V2" ]; then
  pass "volume keys lower and raise the volume" "$V1% -> $V2% -> $V3%"
else fail "volume keys lower and raise the volume" "$V1% -> $V2% -> $V3%"; fi
# the brightness keys: bound to the keys helper, which asks logind.
# QEMU has no backlight: the helper is run from inside the desktop
# session (moved into its cgroup, as an app of the session) on a fake
# backlight folder, and logind must refuse only the missing device, not
# the caller (no seat, access denied): with a real panel it sets it.
check "brightness keys bound to the keys helper" \
  vssh "grep -q 'XF86MonBrightnessUp' /etc/xdg/gooseberry/openbox/rc.xml && grep -q 'keys brightness-up' /etc/xdg/gooseberry/openbox/rc.xml && test -x /usr/libexec/gooseberry/keys"
vx "rm -rf /tmp/fakebl /tmp/bl.pid /tmp/bl.go; mkdir -p /tmp/fakebl/gb_backlight; echo 100 > /tmp/fakebl/gb_backlight/max_brightness; echo 50 > /tmp/fakebl/gb_backlight/brightness; echo raw > /tmp/fakebl/gb_backlight/type; setsid sh -c 'echo \$\$ > /tmp/bl.pid; while [ ! -e /tmp/bl.go ]; do sleep 0.2; done; GOOSEBERRY_BACKLIGHT_DIR=/tmp/fakebl /usr/libexec/gooseberry/keys brightness-up' >/tmp/bl.log 2>&1 &" >/dev/null 2>&1
wait_for 10 vssh "test -s /tmp/bl.pid" >/dev/null 2>&1
vsudo "cat /tmp/bl.pid > /sys/fs/cgroup\$(grep -o '/user.slice/.*' /proc/\$(pgrep -u $USER_NAME -x cocon-session | head -1)/cgroup)/cgroup.procs" >>"$OUT/run.log" 2>&1
vssh "touch /tmp/bl.go"; sleep 3
BL="$(vssh 'cat /tmp/bl.log' 2>/dev/null | tr '\n' ' ')"
if grep -q "backlight:gb_backlight" <<<"$BL" && ! grep -qiE "seat|denied|not allowed" <<<"$BL"; then
  pass "brightness key: logind accepts the desktop session's call" "$BL"
else fail "brightness key: logind accepts the desktop session's call" "$BL"; fi
shot 21-panel-volume

# battery: no VM check. QEMU has no battery device and Debian builds no
# test_power module; the panel's battery code is Cocon's, unchanged.

# ---------- obsolete hardware (gooseberry-settings 0.4.0) ----------
log "Obsolete drivers"
LM=$(vsudo "lsmod | grep -E '^(floppy|parport|parport_pc|pcspkr|lp|ppdev) ' | cut -d' ' -f1 | tr '\n' ' '; modprobe floppy 2>/dev/null && echo floppy-loads; modprobe parport_pc 2>/dev/null && echo parport-loads" 2>&1)
if [ -z "$(echo $LM)" ]; then pass "floppy, parallel port and PC speaker drivers are not loaded and do not load"
else fail "floppy, parallel port and PC speaker drivers are not loaded and do not load" "$(echo $LM)"; fi
# dpkg path-exclude keeps files out of a package being unpacked; a file
# already there stays: remove it, reinstall the kernel, it must not return
KREL=$(vssh "uname -r")
vsudo "rm -f /usr/lib/modules/$KREL/kernel/drivers/block/floppy.ko* /usr/lib/modules/$KREL/kernel/drivers/parport/parport_pc.ko*; DEBIAN_FRONTEND=noninteractive apt-get install -y -q --reinstall linux-image-$KREL" >>"$OUT/run.log" 2>&1
if vssh "! ls /usr/lib/modules/$KREL/kernel/drivers/block/floppy.ko* /usr/lib/modules/$KREL/kernel/drivers/parport/parport_pc.ko* >/dev/null 2>&1 && test -d /usr/lib/modules/$KREL/kernel/drivers/net/ethernet && dpkg -L linux-image-$KREL | grep -q 'drivers/block/floppy.ko'"; then
  pass "a kernel package installs without the obsolete drivers (dpkg path-exclude)"
else fail "a kernel package installs without the obsolete drivers (dpkg path-exclude)"; fi

# ---------- Welcome: the look page draws its previews ----------
# (a missing python3-gi-cairo left them blank: TypeError on every draw)
vx "pkill -f '^/usr/bin/python3 /usr/bin/gooseberry-welcome'" >/dev/null 2>&1
vx "(gooseberry-welcome >/tmp/welcome.err 2>&1 &); sleep 4; xdotool search --onlyvisible --classname gooseberry-welcome windowactivate; sleep 0.5; xdotool key Return" >/dev/null 2>&1
sleep 3; shot 22b-welcome-look
check "Welcome draws the look previews without errors" vssh "! grep -qE 'Traceback|TypeError|Error:' /tmp/welcome.err"
vx "pkill -f '^/usr/bin/python3 /usr/bin/gooseberry-welcome'" >/dev/null 2>&1

# ---------- Welcome: profiles (what the computer is for) ----------
log "Welcome profiles"
check "the features helper refuses a profile group" \
  vsudo "/usr/libexec/gooseberry/features install profile:developer | grep -q '^error unknown feature'"
check "the features helper refuses a list with one unknown feature" \
  vsudo "/usr/libexec/gooseberry/features install git 'bash;id' | grep -q '^error unknown feature'"
vx "rm -f ~/.config/gooseberry/profiles; pkill -u $USER_NAME -f '^/usr/bin/python3 /usr/bin/gooseberry-welcome'; (gooseberry-welcome >/tmp/welcome.err 2>&1 &)" >/dev/null 2>&1
wait_for 15 vx "xdotool search --onlyvisible --classname gooseberry-welcome" >/dev/null 2>&1; sleep 2
# hello -> look -> profiles
vx "xdotool search --onlyvisible --classname gooseberry-welcome windowactivate; sleep 0.5; xdotool key Return; sleep 1; xdotool key Return" >/dev/null 2>&1
sleep 2; shot 23p1-profiles
vx "pkill -u $USER_NAME -f '^/usr/bin/python3 /usr/bin/gooseberry-welcome'" >/dev/null 2>&1
# as after a click on Developer: the choice is saved, the features page marks its apps
vssh "mkdir -p ~/.config/gooseberry && echo developer > ~/.config/gooseberry/profiles"
vx "(gooseberry-welcome --features >>/tmp/welcome.err 2>&1 &)" >/dev/null 2>&1
wait_for 15 vx "xdotool search --onlyvisible --classname gooseberry-welcome" >/dev/null 2>&1; sleep 2
shot 23p3-features-picked
check "Welcome profiles and grouped features run without errors" vssh "! grep -qE 'Traceback|TypeError|Error:' /tmp/welcome.err"
vx "pkill -u $USER_NAME -f '^/usr/bin/python3 /usr/bin/gooseberry-welcome'" >/dev/null 2>&1
# the Developer picks through the helper in one run (as "Install 4" does)
if [ "${SLOW_FEATURES:-1}" = 1 ]; then
  check "Developer features install in one helper run" \
    vsudo "/usr/libexec/gooseberry/features install git devtools vscode containers > /tmp/dev.log 2>&1; tail -1 /tmp/dev.log | grep -qx done"
  check "git, gcc, VS Code and podman work" vssh "git --version && gcc --version && code --version && podman --version" 
  check "VS Code comes from the Gooseberry source only (no second Microsoft source)" \
    vssh "test -f /etc/apt/sources.list.d/gooseberry-vscode.sources && ! ls /etc/apt/sources.list.d/ | grep -qE '^vscode\\.(list|sources)$'"
  check "apt update clean after VS Code (no conflicting Signed-By)" vsudo "apt-get update 2>&1 | grep -qE '^(E|W):' && exit 1 || exit 0"
  check "removing VS Code removes its apt source" \
    vsudo "/usr/libexec/gooseberry/features remove vscode | tail -1 | grep -qx done && ! test -e /etc/apt/sources.list.d/gooseberry-vscode.sources"
  vsudo "/usr/libexec/gooseberry/features remove git devtools containers" >/dev/null 2>&1
fi
if [ "${GAMER:-0}" = 1 ]; then
  check "Gamer features install (contrib, i386, Steam installer)" \
    vsudo "/usr/libexec/gooseberry/features install steam gaming > /tmp/gamer.log 2>&1; tail -1 /tmp/gamer.log | grep -qx done"
  check "i386 added and Steam installer present" vssh "dpkg --print-foreign-architectures | grep -qx i386 && dpkg -s steam-installer | grep -q 'install ok installed'"
  check "contrib added for Debian's archives only (not the Gooseberry repository)" \
    vssh "test -f /etc/apt/sources.list.d/gooseberry-contrib.sources && ! grep -q gooseberryos /etc/apt/sources.list.d/gooseberry-contrib.sources"
  check "apt update clean after the Gamer features" vsudo "! apt-get update 2>&1 | grep -qE '^(W|E):'"
  vssh "tail -5 /tmp/gamer.log" >>"$OUT/run.log" 2>&1
  vsudo "/usr/libexec/gooseberry/features remove steam gaming" >/dev/null 2>&1
fi

# ---------- optional features (gooseberry-welcome) ----------
log "Optional features"
check "Firefox installs through the features helper" \
  vsudo "/usr/libexec/gooseberry/features install firefox | tail -1 | grep -qx done && dpkg -s firefox-esr >/dev/null 2>&1"
check "Firefox becomes the default browser once added" vx "[ \"\$($HTTPS_DEFAULT)\" = firefox-esr.desktop ]"
check "Firefox is removed through the features helper" \
  vsudo "/usr/libexec/gooseberry/features remove firefox | tail -1 | grep -qx done && ! dpkg -s firefox-esr 2>/dev/null | grep -q '^Status: install ok installed'"
check "GNOME Web is the default browser again" vx "[ \"\$($HTTPS_DEFAULT)\" = org.gnome.Epiphany.desktop ]"
check "the features helper refuses an unknown feature" \
  vsudo "/usr/libexec/gooseberry/features install 'bash;id' | grep -q '^error unknown feature'"
# as a user does it: Optional Features, a switch, the password in the
# polkit card (cocon-polkit)
vx "gooseberry-welcome --features >/dev/null 2>&1 &" >/dev/null 2>&1
wait_for 15 vx "xdotool search --onlyvisible --classname gooseberry-welcome" >/dev/null 2>&1; sleep 2
shot 23a-optional-features
# ssh is no desktop session: the command waits until root has moved it
# into the session's cgroup, where logind (and so polkit) sees it as part
# of the active desktop session, as an app started from the dock
vx "rm -f /tmp/feat.pid /tmp/feat.go; setsid sh -c 'echo \$\$ > /tmp/feat.pid; while [ ! -e /tmp/feat.go ]; do sleep 0.2; done; pkexec /usr/libexec/gooseberry/features apply earlyoom spellcheck' >/tmp/feat.log 2>&1 &" >/dev/null 2>&1
wait_for 10 vssh "test -s /tmp/feat.pid" >/dev/null 2>&1
vsudo "cat /tmp/feat.pid > /sys/fs/cgroup\$(grep -o '/user.slice/.*' /proc/\$(pgrep -u $USER_NAME -x cocon-session | head -1)/cgroup)/cgroup.procs" >>"$OUT/run.log" 2>&1
vssh "touch /tmp/feat.go"
if wait_for 15 vx "xdotool search --onlyvisible --classname cocon-polkit"; then
  sleep 1; shot 23b-polkit-dialog
  vx "xdotool type --delay 40 '$USER_PASS'; xdotool key Return" >/dev/null 2>&1
fi
if wait_for 120 vssh "tail -1 /tmp/feat.log | grep -qx done && dpkg -s earlyoom hunspell-en-us 2>/dev/null | grep -c '^Status: install ok installed' | grep -qx 2"; then
  pass "two features install as the user, after one password (pkexec apply, polkit)"
  vsudo "/usr/libexec/gooseberry/features remove spellcheck" >/dev/null 2>&1
else fail "two features install as the user, after one password (pkexec apply, polkit)" "$(vssh 'tail -3 /tmp/feat.log; cat /proc/$(cat /tmp/feat.pid)/cgroup' 2>&1 | tr '\n' ' ')"; fi
vx "pkill -u $USER_NAME -f '^/usr/bin/python3 /usr/bin/gooseberry-welcome'" >/dev/null 2>&1

# ---------- 0.6.1: Welcome apply, lock wait, new features ----------
log "0.6.1 checks"
F=/usr/libexec/gooseberry/features
check "Wi-Fi regulatory database installed (wireless-regdb)" vssh "test -e /lib/firmware/regulatory.db"
check "the features helper's apply refuses a profile group" \
  vsudo "$F apply +git -profile:developer | grep -q '^error unknown feature'"
check "the features helper's apply refuses an unknown feature" \
  vsudo "$F apply git '-bash;id' | grep -q '^error unknown feature'"
# another package manager holds the lock (apt-daily after the first boot):
# the helper waits for it instead of failing at once
# (an fcntl lock, as apt takes it; flock(1) locks are separate on Linux)
vsudo "systemd-run --unit=gb-lock-test python3 -c 'import fcntl, time; f = open(\"/var/lib/dpkg/lock-frontend\", \"w\"); fcntl.lockf(f, fcntl.LOCK_EX); time.sleep(20)'" >>"$OUT/run.log" 2>&1
sleep 1
check "a feature installs while another package manager holds the lock (waits)" \
  vsudo "$F install imagemagick > /tmp/lock.log 2>&1; grep -q 'Waiting for another software update' /tmp/lock.log && tail -1 /tmp/lock.log | grep -qx done"
check "ImageMagick works" vssh "convert -version | grep -q ImageMagick"
check "one apply removes and installs (-imagemagick +spellcheck)" \
  vsudo "$F apply -imagemagick +spellcheck | tail -1 | grep -qx done && ! command -v convert && dpkg -s hunspell-en-us | grep -q 'install ok installed'"
vsudo "$F remove spellcheck" >/dev/null 2>&1
if [ "${SLOW_FEATURES:-1}" = 1 ]; then
  check "Git brings the SSH client" vsudo "$F install git | tail -1 | grep -qx done && ssh -V"
  # the test's own ssh server depends on openssh-client: removing Git must
  # keep both (0.6.1 removed the SSH server with it)
  check "removing Git keeps a package another one needs (the SSH server)" \
    vsudo "$F remove git | tail -1 | grep -qx done && ! command -v git && dpkg -s openssh-server openssh-client | grep -c '^Status: install ok installed' | grep -qx 2"
  check "Ruby (with Bundler) and Build tools install" \
    vsudo "$F install ruby devtools | tail -1 | grep -qx done"
  check "bundle and a native gem work for the user" vssh "bundle --version && gem install --user-install --no-document json -v 2.7.2 >/dev/null && ruby -e 'require \"json\"'"
  check "removing Ruby removes Bundler" vsudo "$F remove ruby | tail -1 | grep -qx done && ! command -v bundle"
  vsudo "$F remove git devtools" >/dev/null 2>&1
  check "Google Chrome installs from the Gooseberry source" \
    vsudo "$F install chrome > /tmp/chrome.log 2>&1; tail -1 /tmp/chrome.log | grep -qx done"
  check "Google Chrome runs" vssh "google-chrome --version"
  check "Chrome's own apt source stays off (one Google source)" \
    vssh "test -f /etc/apt/sources.list.d/gooseberry-google-chrome.sources && ! test -e /etc/apt/sources.list.d/google-chrome.list"
  check "apt update clean after Chrome" vsudo "! apt-get update 2>&1 | grep -qE '^(W|E):'"
  check "Chrome is the default browser without Firefox" vx "[ \"\$($HTTPS_DEFAULT)\" = google-chrome.desktop ]"
  check "removing Chrome removes its source; GNOME Web is the default again" \
    vsudo "$F remove chrome | tail -1 | grep -qx done && ! ls /etc/apt/sources.list.d/ | grep -qi google"
  check "GNOME Web is the default browser after Chrome" vx "[ \"\$($HTTPS_DEFAULT)\" = org.gnome.Epiphany.desktop ]"
fi
# every profile ticks Multimedia codecs
check "every Welcome profile includes Multimedia codecs" \
  vssh "python3 -c \"
import configparser; c = configparser.ConfigParser(interpolation=None); c.read('/usr/share/gooseberry/features.conf')
ps = [s for s in c.sections() if s.startswith('profile:')]
assert ps and all('codecs' in c[s]['features'].split(';') for s in ps)\""

# ---------- 0.6.1: coloured terminal, home defaults ----------
check "a new home gets a coloured prompt and grep colours" \
  vssh "TERM=xterm-256color bash -ic 'echo \"\$PS1\"; alias grep' 2>/dev/null | grep -q '033\\[' && TERM=xterm-256color bash -ic 'alias grep' 2>/dev/null | grep -q color=auto"
vssh "mv ~/.bashrc ~/.bashrc.gbtest; rm -f ~/.bash_aliases"
check "home-defaults puts back a missing .bashrc and .bash_aliases" \
  vssh "/usr/libexec/gooseberry/home-defaults && test -f ~/.bashrc && test -f ~/.bash_aliases"
check "home-defaults never overwrites" \
  vssh "echo '# mine' > ~/.bash_aliases && /usr/libexec/gooseberry/home-defaults && grep -qx '# mine' ~/.bash_aliases"
vssh "mv ~/.bashrc.gbtest ~/.bashrc; cp /etc/skel/.bash_aliases ~/.bash_aliases"

# ---------- 0.6.1: battery never above 100 % (cocon patch 0035) ----------
ctrl_bat() {
  vx "pkill -x cocon-ctrl" >/dev/null 2>&1; sleep 1
  in_session "env COCON_CTRL_TEST_BAT=$1 cocon-ctrl --daemon"; sleep 3
  vx "cocon-ctrl --toggle" >/dev/null 2>&1; sleep 2
  vx 'for w in $(xdotool search --classname cocon-ctrl); do i=$(xwininfo -id $w); grep -q IsViewable <<<"$i" && [ "$(sed -n "s/ *Height: //p" <<<"$i")" -gt 100 ] && { echo $(sed -n "s/ *Absolute upper-left X: *//p;s/ *Absolute upper-left Y: *//p;s/ *Width: *//p;s/ *Height: *//p" <<<"$i"); exit 0; }; done; exit 1' 2>/dev/null
}
G100="$(ctrl_bat 100)"; shot qs-bat-100; vx "cocon-ctrl --toggle" >/dev/null 2>&1
G102="$(ctrl_bat 102)"; shot qs-bat-102; vx "cocon-ctrl --toggle" >/dev/null 2>&1
vx "pkill -x cocon-ctrl" >/dev/null 2>&1; in_session "cocon-ctrl --daemon"
if [ -n "$G100" ] && [ "$G100" = "$G102" ] && python3 - "$OUT/qs-bat-100.png" "$OUT/qs-bat-102.png" $G100 <<'PY'
import sys
from PIL import Image, ImageChops
x, y, w, h = map(int, sys.argv[3:7])
# the battery tile only (left of the bottom row of tiles): the memory tile
# next to it changes between the two shots
x, y, w, h = x, y + int(h * 0.58), w // 3, int(h * 0.2)
a, b = (Image.open(f).convert('RGB').crop((x, y, x + w, y + h)) for f in sys.argv[1:3])
sys.exit(0 if ImageChops.difference(a, b).getbbox() is None else 1)
PY
then pass "quick settings show 100 % for a battery that reports 102 %"
else fail "quick settings show 100 % for a battery that reports 102 %" "geometry '$G100' / '$G102'"; fi

# ---------- 0.6.1: Super+T, Super+arrows, edge drag (cocon patch 0037) ----------
log "Window snapping"
vx "pkill -x xfce4-terminal" >/dev/null 2>&1; sleep 1
vx "xdotool key super+t" >/dev/null 2>&1
if wait_for 10 vx "xdotool search --onlyvisible --class xfce4-terminal"; then pass "Super+T opens a terminal"
else fail "Super+T opens a terminal"; fi
sleep 1
TW="$(vx "xdotool search --onlyvisible --class xfce4-terminal | tail -1" 2>/dev/null)"
vx "xdotool windowsize $TW 700 450 windowmove $TW 400 250 windowactivate --sync $TW" >/dev/null 2>&1; sleep 1
# frame x y w h of the terminal; the work area of desktop 0
fgeo() { vx "f=\$(xwininfo -id $TW -children | awk '/Parent window id/{print \$4}'); xwininfo -id \$f | awk '/Absolute upper-left X/{x=\$4}/Absolute upper-left Y/{y=\$4}/Width/{w=\$2}/Height/{h=\$2}END{print x, y, w, h}'" 2>/dev/null; }
maxed() { vx "xprop -id $TW _NET_WM_STATE | grep -q MAXIMIZED_HORZ"; }
read -r WAX WAY WAW WAH <<<"$(vx "xprop -root _NET_WORKAREA | tr -d , | awk '{print \$3, \$4, \$5, \$6}'" 2>/dev/null)"
G0="$(fgeo)"
near() { [ "${1#-}" -le "$2" ] 2>/dev/null; }   # |a| <= b
is_half() { # SIDE: frame at that half of the work area (within the terminal's size steps)
  local x y w h; read -r x y w h <<<"$(fgeo)"
  local want=$WAX; [ "$1" = right ] && want=$((WAX + WAW / 2))
  near $((x - want)) 2 && near $((y - WAY)) 2 && near $((w - WAW / 2)) 12 && near $((h - WAH)) 20
}
vx "xdotool key super+Left" >/dev/null 2>&1; sleep 1; shot snap-left
if is_half left; then pass "Super+Left: the left half of the work area" "$(fgeo)"; else fail "Super+Left: the left half of the work area" "$(fgeo), work area $WAX $WAY $WAW $WAH"; fi
vx "xdotool key super+Right" >/dev/null 2>&1; sleep 1
if [ "$(fgeo)" = "$G0" ]; then pass "Super+Right on the left half: back to the size from before"; else fail "Super+Right on the left half: back to the size from before" "$(fgeo) / $G0"; fi
vx "xdotool key super+Right" >/dev/null 2>&1; sleep 1
if is_half right; then pass "Super+Right: the right half"; else fail "Super+Right: the right half" "$(fgeo)"; fi
vx "xdotool key super+Up" >/dev/null 2>&1; sleep 1
check "Super+Up maximizes" maxed
vx "xdotool key super+Down" >/dev/null 2>&1; sleep 1
if ! maxed && is_half right; then pass "Super+Down on a window maximized from a half: the half again"; else fail "Super+Down on a window maximized from a half: the half again" "$(fgeo)"; fi
vx "xdotool key super+Down" >/dev/null 2>&1; sleep 1
if [ "$(fgeo)" = "$G0" ]; then pass "Super+Down on a half: the size from before"; else fail "Super+Down on a half: the size from before" "$(fgeo) / $G0"; fi
vx "xdotool key super+h" >/dev/null 2>&1; sleep 1
check "Super+H minimizes the window" vx "xprop -id $TW WM_STATE | grep -q Iconic"
# GNOME's keys (cocon patch 0053): the terminal is the dock's third app
is_active() { vx "[ \"\$(xdotool getactivewindow)\" = $TW ]"; }
desk_is() { vx "[ \"\$(wmctrl -d | awk '\$2==\"*\"{print \$1}')\" = $1 ]"; }
vx "xdotool key super+3" >/dev/null 2>&1; sleep 1.5
check "Super+3 brings the dock's third app up (the terminal)" is_active
vx "xdotool key super+3" >/dev/null 2>&1; sleep 1.5
check "Super+3 again does not minimize it" is_active
vx "xdotool key super+shift+Next" >/dev/null 2>&1; sleep 1
check "Super+Shift+Page Down takes the window to the next desktop" eval 'desk_is 1 && is_active'
vx "xdotool key super+shift+Prior" >/dev/null 2>&1; sleep 1
check "Super+Shift+Page Up takes it back" eval 'desk_is 0 && is_active'
vx "xdotool key super+Next" >/dev/null 2>&1; sleep 1
check "Super+Page Down goes to the next desktop" desk_is 1
vx "xdotool key super+Prior" >/dev/null 2>&1; sleep 1
check "Super+Page Up goes back" desk_is 0
# the window switcher (0.6.8): Alt+Tab and Super+Tab, a row of icons in the
# colours of the theme
in_session "cocon-edit /etc/hosts"
wait_for 10 vx "xdotool search --onlyvisible --class cocon-edit"; sleep 1
EW="$(vx "xdotool search --onlyvisible --class cocon-edit | tail -1" 2>/dev/null)"
ed_active() { vx "[ -n '$EW' ] && [ \"\$(xdotool getactivewindow)\" = '$EW' ]"; }
vx "xdotool windowactivate --sync $TW; sleep 0.5; xdotool windowactivate --sync $EW" >/dev/null 2>&1; sleep 1
vx "xdotool key alt+Tab" >/dev/null 2>&1; sleep 1
check "Alt+Tab goes to the window used before" is_active
vx "xdotool key super+Tab" >/dev/null 2>&1; sleep 1
check "Super+Tab does too" ed_active
# NAME RRGGBB: the middle of the screen has the switcher's background with
# the keys held, and not without them
switcher_colour() { python3 - "$OUT/$1-before.png" "$OUT/$1.png" "$2" <<'PY'
import sys
from PIL import Image
want = tuple(int(sys.argv[3][i:i + 2], 16) for i in (0, 2, 4))
def part(f):
    im = Image.open(f).convert('RGB'); w, h = im.size
    px = list(im.crop((w // 2 - 150, h // 2 - 35, w // 2 + 150, h // 2 + 35)).getdata())
    return sum(max(abs(a - b) for a, b in zip(p, want)) <= 2 for p in px) / len(px)
before, now = part(sys.argv[1]), part(sys.argv[2])
print('switcher background: %.2f before, %.2f now' % (before, now))
sys.exit(0 if now > .4 and before < .2 else 1)
PY
}
for m in light:Gooseberry:ebebed dark:Gooseberry-Dark:303133; do
  IFS=: read -r mode theme colour <<<"$m"
  vx "cocon-ctrl --theme $mode" >>"$OUT/run.log" 2>&1
  wait_for 20 vx "xprop -root _OB_THEME | grep -q '\"$theme\"'"; sleep 2
  vx "xdotool windowactivate --sync $TW" >/dev/null 2>&1; sleep 1
  shot switcher-$mode-before
  vx "xdotool keydown alt key Tab" >/dev/null 2>&1; sleep 1.5
  shot switcher-$mode
  vx "xdotool keyup alt" >/dev/null 2>&1; sleep 1
  check "the window switcher has the $mode theme's colours" switcher_colour switcher-$mode $colour
  check "releasing Alt goes to the chosen window ($mode)" ed_active
done
vx "cocon-ctrl --theme mixed" >>"$OUT/run.log" 2>&1; sleep 3
vx "pkill -x cocon-edit; xdotool windowactivate --sync $TW" >/dev/null 2>&1; sleep 1
vx "xdotool key Print" >/dev/null 2>&1
if wait_for 10 vx "xdotool search --onlyvisible --class cocon-shot"; then pass "Print opens the screenshot tool"
else fail "Print opens the screenshot tool"; fi
shot print-key
vx "pkill -x cocon-shot" >/dev/null 2>&1; sleep 1
vx "xdotool windowactivate --sync $TW" >/dev/null 2>&1; sleep 1
# drag by the title bar (xdotool moves the pointer like a mouse)
drag_to() {
  local x y w h; read -r x y w h <<<"$(fgeo)"
  vx "xdotool mousemove $((x + w / 2)) $((y + 12)) sleep 0.2 mousedown 1 sleep 0.2 mousemove $((x + w / 2 + 30)) $((y + 40)) sleep 0.3 mousemove $1 $2 sleep 0.6" >/dev/null 2>&1
  [ -n "${3:-}" ] && shot "$3"
  PREVIEW="$(vx "xdotool search --onlyvisible --classname cocon-snap-preview" 2>/dev/null | head -1)"
  vx "xdotool mouseup 1" >/dev/null 2>&1; sleep 1
}
drag_to $((WAX + WAW / 2)) 2 snap-preview-top
[ -n "$PREVIEW" ] && pass "a preview shows while a window is held at the top" || fail "a preview shows while a window is held at the top"
check "a window dragged to the top is maximized" maxed
drag_to $((WAX + WAW / 2)) $((WAY + WAH / 2))
if ! maxed && near $(( $(fgeo | cut -d' ' -f3) - $(cut -d' ' -f3 <<<"$G0") )) 0; then pass "a maximized window dragged away gets its size from before"
else fail "a maximized window dragged away gets its size from before" "$(fgeo) / $G0"; fi
drag_to $((WAX + 2)) $((WAY + WAH / 2)) snap-preview-left
if is_half left; then pass "a window dragged to the dock's edge fills the left half"; else fail "a window dragged to the dock's edge fills the left half" "$(fgeo)"; fi
drag_to $((WAX + WAW - 1)) $((WAY + WAH / 2))
if is_half right; then pass "a window dragged to the right edge fills the right half"; else fail "a window dragged to the right edge fills the right half" "$(fgeo)"; fi
check "dragging to an edge does not switch the desktop" vx "xprop -root _NET_CURRENT_DESKTOP | grep -q '= 0$'"
drag_to $((WAX + WAW / 2)) $((WAY + WAH / 2))
if near $(( $(fgeo | cut -d' ' -f3) - $(cut -d' ' -f3 <<<"$G0") )) 0; then pass "a half-screen window dragged away gets its size from before"
else fail "a half-screen window dragged away gets its size from before" "$(fgeo) / $G0"; fi

# a window with its own header bar has no title bar of Openbox: it asks to be
# moved, which Openbox ignores while it is maximized (cocon patch 0060)
vssh "cat > /tmp/csd.py" <<'PY'
import gi; gi.require_version('Gtk', '3.0')
from gi.repository import Gtk
w = Gtk.Window(); w.set_titlebar(Gtk.HeaderBar(title='csd', show_close_button=True))
w.set_default_size(700, 450); w.set_wmclass('csdtest', 'csdtest'); w.show_all(); Gtk.main()
PY
vx "setsid python3 /tmp/csd.py >/dev/null 2>&1 < /dev/null &" >/dev/null 2>&1
if wait_for 15 vx "xdotool search --onlyvisible --class csdtest"; then
  TERMW=$TW; TW="$(vx "xdotool search --onlyvisible --class csdtest | tail -1" 2>/dev/null)"
  vx "xdotool windowactivate --sync $TW key super+Up" >/dev/null 2>&1; sleep 1
  check "a header bar window maximizes" maxed
  drag_to $((WAX + WAW / 2)) $((WAY + WAH / 2))
  if ! maxed; then pass "a maximized header bar window can be dragged off"; else fail "a maximized header bar window can be dragged off" "$(fgeo)"; fi
  vx "xdotool key super+Up" >/dev/null 2>&1; sleep 1
  drag_to $((WAX + 2)) $((WAY + WAH / 2)) snap-header-bar-left
  if ! maxed && is_half left; then pass "a maximized header bar window dragged to the dock's edge fills the left half"
  else fail "a maximized header bar window dragged to the dock's edge fills the left half" "$(fgeo)"; fi
  vx "pkill -f /tmp/csd.py" >/dev/null 2>&1; TW=$TERMW
  vx "xdotool windowactivate --sync $TW" >/dev/null 2>&1; sleep 1
else fail "a header bar window opens"; fi

# ---------- 0.6.1: maximized windows have square corners (picom) ----------
vx "xdotool key super+Up" >/dev/null 2>&1; sleep 1.5; shot maximized-corners
if python3 - "$OUT/maximized-corners.png" "$WAX" "$WAY" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert('RGB'); x, y = int(sys.argv[2]), int(sys.argv[3])
# the window's top edge (its 1 px border line) reaches its very corner
# (rounded: the panel or the wallpaper shows there)
c, inside = im.getpixel((x, y)), im.getpixel((x + 14, y))
sys.exit(0 if max(abs(a - b) for a, b in zip(c, inside)) <= 12 else 1)
PY
then pass "a maximized window has square corners"; else fail "a maximized window has square corners"; fi
vx "xdotool key super+Down; pkill -x xfce4-terminal" >/dev/null 2>&1

# ---------- 0.6.1: no desktop icons behind the overview and the app grid (cocon patch 0036) ----------
vssh "mkdir -p ~/Desktop && echo test > ~/Desktop/icon-test.txt"; sleep 3
vx "cocon-dash --overview" >/dev/null 2>&1; sleep 2.5; shot overview-icon
vx "cocon-dash --hide; sleep 1; cocon-dash --toggle-apps" >/dev/null 2>&1; sleep 2.5; shot apps-icon
vx "cocon-dash --hide" >/dev/null 2>&1
vssh "rm -f ~/Desktop/icon-test.txt"; sleep 3
vx "cocon-dash --overview" >/dev/null 2>&1; sleep 2.5; shot overview-noicon
vx "cocon-dash --hide; sleep 1; cocon-dash --toggle-apps" >/dev/null 2>&1; sleep 2.5; shot apps-noicon
vx "cocon-dash --hide" >/dev/null 2>&1
same_area() { # A B: the top-left desktop icon area is the same in both
  python3 - "$OUT/$1.png" "$OUT/$2.png" "$WAX" "$WAY" <<'PY'
import sys
from PIL import Image, ImageChops, ImageStat
x, y = int(sys.argv[3]), int(sys.argv[4])
a, b = (Image.open(f).convert('L').crop((x, y, x + 110, y + 110)) for f in sys.argv[1:3])
# mean difference: an icon changes it a lot, the search field's cursor not
sys.exit(0 if ImageStat.Stat(ImageChops.difference(a, b)).mean[0] <= 3 else 1)
PY
}
same_area overview-icon overview-noicon && pass "no desktop icon behind the overview" || fail "no desktop icon behind the overview"
same_area apps-icon apps-noicon && pass "no desktop icon behind the app grid" || fail "no desktop icon behind the app grid"

# ---------- 0.6.4: memory, what does not run (cocon patch 0042) ----------
log "Memory: what does not run"
# no modem in the VM: ModemManager is skipped at boot (its unit's
# ConditionPathExistsGlob), whatever NetworkManager asks over D-Bus
check "no ModemManager without a modem" \
  vssh "! pgrep -x ModemManager && systemctl show -p ConditionResult ModemManager | grep -qx ConditionResult=no"
# virtual card without 3D: no glamor attempt, no llvmpipe heap in Xorg
if vssh "readlink /sys/class/drm/card0/device/driver | grep -qE '/(bochs-drm|cirrus|cirrus-qemu|qxl|hyperv_drm|vboxvideo)\$'"; then
  check "Xorg: no glamor on a virtual card without 3D" vsudo "grep -q 'glamor disabled' /var/log/Xorg.0.log"
fi
# Bluetooth without Blueman's applet: two virtual controllers (btvirt on
# /dev/vhci), hci1 pairs with hci0 through bluetoothctl; hci0's side asks
# the session's default agent, cocon-ctrl, which shows its card
if vsudo "/usr/libexec/gooseberry/features install bluetooth | tail -1 | grep -qx done && apt-get install -y -q bluez-test-tools && modprobe hci_vhci" >>"$OUT/run.log" 2>&1; then
  pass "Bluetooth feature installs"
  # the applet is started over D-Bus by systemd: it must know the desktop
  # to read the [org.blueman.general:Cocon] defaults (no tray icon)
  check "D-Bus activated programs know the desktop (XDG_CURRENT_DESKTOP=Cocon)" \
    vssh "systemctl --user show-environment | grep -qx XDG_CURRENT_DESKTOP=Cocon"
  check "Blueman's autostart entry is hidden in the Cocon session" \
    vssh "grep -qx 'NotShowIn=Cocon;' /etc/xdg/gooseberry/autostart/blueman.desktop"
  vsudo "(btvirt -l2 >/tmp/btvirt.log 2>&1 &); sleep 3; for i in 0 1; do btmgmt --index \$i power on; done" >>"$OUT/run.log" 2>&1
  A0=$(vsudo "btmgmt --index 0 info" 2>/dev/null | awk '/addr/ {print $2; exit}')
  A1=$(vsudo "btmgmt --index 1 info" 2>/dev/null | awk '/addr/ {print $2; exit}')
  vsudo "{ echo 'select $A0'; echo 'pairable on'; echo 'discoverable on'; sleep 1; } | bluetoothctl" >>"$OUT/run.log" 2>&1
  # bluetoothctl's own agent answers hci1's side (DisplayYesNo: the same
  # code on both sides, numeric comparison)
  vsudo "( { echo 'agent DisplayYesNo'; sleep 1; echo 'select $A1'; sleep 1; echo 'scan on'; sleep 6; echo 'scan off'; \
    echo 'pair $A0'; sleep 4; echo yes; sleep 25; } | bluetoothctl > /tmp/pair.log 2>&1 ) < /dev/null > /dev/null 2>&1 &" >/dev/null 2>&1
  if wait_for 25 vx "xdotool search --onlyvisible --name '^Bluetooth\$'"; then
    sleep 1; shot 24a-bluetooth-pair
    pass "pairing request shows cocon-ctrl's card"
    vx "xdotool key Return" >/dev/null 2>&1
  else fail "pairing request shows cocon-ctrl's card"; fi
  BTDEV=/org/bluez/hci0/dev_$(echo "$A1" | tr : _)
  if wait_for 20 vsudo "busctl --system get-property org.bluez $BTDEV org.bluez.Device1 Paired | grep -qx 'b true'"; then
    pass "Pair on the card pairs the device"
    # the virtual controllers may report Paired once before the card is
    # answered; the trust follows the Paired that comes after it
    check "a device paired through the card is trusted" \
      wait_for 10 vsudo "busctl --system get-property org.bluez $BTDEV org.bluez.Device1 Trusted | grep -qx 'b true'"
  else fail "Pair on the card pairs the device" "$(vssh 'tail -5 /tmp/pair.log' 2>&1 | tr -d '\r' | tr '\n' ' ')"; fi
  check "no Blueman applet or obexd before Devices is opened" vssh "! pgrep -x blueman-applet && ! pgrep -x obexd"
  vx "blueman-manager >/dev/null 2>&1 &" >/dev/null 2>&1
  check "Devices (blueman-manager) starts the applet" wait_for 20 vssh "pgrep -x blueman-applet"
  sleep 2; shot 24b-bluetooth-devices
  # two commands: chained, xdotool sends the key as a synthetic event,
  # which GTK ignores
  vx "xdotool search --onlyvisible --class blueman-manager windowactivate --sync; xdotool key ctrl+q" >/dev/null 2>&1
  check "closing Devices stops the applet and obexd" wait_for 20 vssh "! pgrep -x blueman-applet && ! pgrep -x obexd"
  vsudo "pkill -x bluetoothctl; pkill -x btvirt; apt-get remove -y -q bluez-test-tools; /usr/libexec/gooseberry/features remove bluetooth" >>"$OUT/run.log" 2>&1
else fail "Bluetooth feature installs"; fi

# ---------- 0.6.4: a feature removes only what it installed ----------
log "Feature records"
st_inst() { echo "dpkg-query -W -f '\${db:Status-Status}' $1 2>/dev/null | grep -qx installed"; }
vsudo "DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends simple-scan" >>"$OUT/run.log" 2>&1
check "Scanner feature installs, its record lists only what it added" \
  vsudo "/usr/libexec/gooseberry/features install scanner | tail -1 | grep -qx done && grep -qx sane-airscan /var/lib/gooseberry/features/scanner && ! grep -qx simple-scan /var/lib/gooseberry/features/scanner"
check "removing the feature keeps simple-scan (installed before), removes sane-airscan" \
  vsudo "/usr/libexec/gooseberry/features remove scanner | tail -1 | grep -qx done && $(st_inst simple-scan) && ! $(st_inst sane-airscan) && ! test -e /var/lib/gooseberry/features/scanner"
vsudo "apt-get remove -y -q simple-scan" >>"$OUT/run.log" 2>&1
