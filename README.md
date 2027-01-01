# Cocon VM test

`run.sh` tests the Cocon Debian package in a throwaway KVM virtual machine.
It changes nothing on the host and needs no root.

```sh
./run.sh                      # newest ../cocon/dist/cocon_*_amd64.deb
./run.sh path/to/cocon.deb    # a given package
GUI=1 ./run.sh                # watch the VM screen while it runs
FULLSCREEN=0 GUI=1 ./run.sh   # same, in a window instead of full screen
KEEP=1 ./run.sh               # leave the VM running afterwards
```

The exit status is 0 when every check passes.

```sh
./run.sh --desktop            # Cocon plus the Gooseberry packages, 2 GB VM
./bench.sh                    # idle memory: cocon, lxqt, lxqt-core
MEM=4096 SETTLE=120 ./bench.sh gooseberry gnome   # the website comparison
./fm-bench.sh                 # file managers: disk, start time, memory
APT_REPO=https://gooseberryos.org/apt ./run.sh --desktop   # install from the apt repository
./upgrade-test.sh NEW_REPO       # install from the published repo, upgrade to NEW_REPO
./suspend-test.py COCON.deb [GOOSEBERRY_BASE.deb]   # locked before every suspend, Bluetooth hook for HP
./hwtest-vm.sh [stick.img|ISO] # the hardware test stick, booted from USB with Secure Boot
```

## What it does

1. Downloads the Debian 13 generic cloud image once, checks its SHA512
   sum and caches it in `$WORK` (default `/var/tmp/gooseberry-vm`).
2. Boots a fresh copy-on-write disk with KVM. cloud-init gets its
   settings from a small local HTTP server: user `gooseberry`, password
   `tour`, in group `sudo`, plus an SSH key for the script.
3. Installs Xorg, a few test tools (xdotool, x11-utils), a browser
   (`BROWSER=firefox-esr` by default, `BROWSER=` for none) and the
   package with its recommended packages.
4. Makes cocon-dm the display manager and reboots.
5. Drives the real screen through QEMU's QMP socket (`qmp.py`): takes
   screenshots and types at the greeter, the polkit dialog, cocon-su and
   the screen lock.

## Checks

- Package installed; cocon-lock setuid root; cocon-dm shipped but not
  enabled; PAM services, wallpapers and x-terminal-emulator present.
- cocon-dm starts at boot. A wrong password is refused. The right
  password opens a logind session: Type=x11, Class=user, State=active,
  Service=cocon-dm, Seat=seat0, VTNr=7, with /run/user/UID.
- cocon-session, cocon-panel, cocon-dock, cocon-files (desktop) and
  lxpolkit run in the session. Once the welcome window is closed, the
  dock shows by itself (it hides while a normal window is open).
- The Terminal launcher opens a terminal (whatever x-terminal-emulator
  is). Files' "Open Terminal Here" (F4) opens a shell in the shown
  folder. The Trash launcher opens the trash.
- `cocon-prefs --apply` runs.
- `pkexec` asks for the password through lxpolkit and succeeds. It is
  started in a user scope, because a process of the ssh login would ask
  the (missing) agent of the ssh session.
- `cocon-su id -u` asks for the password and runs as root (sudo).
- cocon-lock locks the screen and unlocks with the password.
- Logging out ends the session and the greeter comes back.
- Keyboard layouts on the login screen: written by Settings, loaded without a
  restart, named, changed with Super+Space.
- Restart during an update waits for it, in the dialog and at the greeter;
  Escape or a second click gives it up.
- Keyboard layouts: loaded from keyboard.conf, Super+Space changes them, the
  panel names the one in use, loaded again when a new keyboard resets them.

## Gooseberry desktop checks (`--desktop`)

`desktop-checks.sh`, run in the same session with the packages of
`../gooseberry-desktop/dist` installed:

- Memory used after login (MemTotal - MemAvailable) within
  `MEM_BUDGET` (700 MiB by default) in a 2 GB VM.
- `XDG_CONFIG_DIRS` starts with `/etc/xdg/gooseberry`; Openbox reads
  the Gooseberry rc.xml and theme; the dock is on the left without a
  user setting.
- picom started by cocon-session, holding `_NET_WM_CM_S0`, one
  instance only; the dock has a 32-bit (alpha) visual. With glx made
  unusable (`__GLX_VENDOR_LIBRARY_NAME` set to a missing vendor),
  gooseberry-compositor falls back to xrender without blur.
- XSETTINGS: Gooseberry theme, Adwaita icons and cursor, Cantarell 11;
  light wallpaper shown (screen brightness).
- Dark mode (`cocon-ctrl --theme dark`): GTK and Openbox themes
  Gooseberry-Dark, prefer-dark set, dark wallpaper; another accent
  recolours a copy of the theme (GTK and Openbox); back to the default
  accent and to light mode.
- A virtual multi-touch clickpad (`vtouchpad.py`, uinput and
  python3-evdev) seen by libinput: tap to click and natural scrolling
  on; a tap gives button 1; two fingers moving up scroll down.
- zram swap active.
- Update notifier: user timer enabled and active; a notification for a
  new update count, not twice for the same count; the service runs.
- Desktop switcher: a swipe, a key or quick switches show one pop-up with
  the pill on the right desktop, above the overview too, and it goes away;
  Openbox's own box does not show, clicks go through, typing still searches
- Software Update: opens from the notification and the launcher, lists real
  updates from a local repository, installs only what is ticked and what
  that needs, keeps the automatic marks; the root helper refuses the rest.
- Automatic security updates: the daily unit installs from Debian security
  only, nothing when switched off; no process waits in memory, a restart is
  not refused meanwhile; the switch; a needed restart is told once.

## Boot splash checks (`--desktop`)

Before the reboot the test VM shows the GRUB menu for 2 seconds on the
screen (the cloud image skips it and uses a serial terminal; a laptop
shows it), and the checks look for the Gooseberry GRUB theme and the
hidden "Loading Linux" lines in `grub.cfg`. The reboot after the install is recorded as screenshots every half second
(`boot/frame-*.png`). `bootframes.py` classifies each frame (splash with
progress bar, logo only, black, console, greeter, themed GRUB menu) and
checks that the GRUB menu shows, that only black frames come between it
and the splash (no text), and that the splash goes straight to the
greeter, with no console or black frame in between. `00-grub.png`,
`00a-boot-splash.png` and `00b-after-splash.png` are copied from those frames. Also checked: `quiet
splash` on the kernel command line, the Plymouth default theme, the theme
in the initramfs, X started with `-background none`, and Plymouth gone
once the greeter is up. The test VM adds `plymouth.ignore-serial-consoles`
because the cloud image also uses a serial console, which laptops do not.

`UEFI=1` boots the VM with OVMF instead of SeaBIOS, the path of most
laptops (EFI framebuffer, then simpledrm, then the real DRM driver).

## Hardware test stick (`hwtest-vm.sh`)

The image has a boot entry "Test this computer" that starts
`gooseberry-hwtest` (in gooseberry-live) in the live session; it saves
its report on the stick's GBREPORTS partition (`make-test-stick.sh` in
gooseberry-live adds it to an ISO). `hwtest-vm.sh` plugs the stick image
into a UEFI VM with Secure Boot as a USB disk, picks the entry, answers
the questions (a volume key is pressed through QEMU), runs suspend and
resume, and then reads the report back from the image.

## Trying it by hand (`try.sh`)

`./try.sh` boots a fresh VM with the newest Cocon and Gooseberry
packages (`run.sh --desktop` with `GUI=1 MANUAL=1`), opens its window
full screen (Ctrl+Alt+F for a window) and stops at the login screen,
leaving the VM running. Log in as
`gooseberry` / `tour`.

| Command | What it does |
| --- | --- |
| `./try.sh` | boot and install (about 10 minutes) |
| `./try.sh swipe 3 -400 0` | 3-finger swipe left (next desktop) |
| `./try.sh swipe 3 0 -300` | 3-finger swipe up (Dash) |
| `./try.sh tap` | one-finger tap |
| `./try.sh screenshot [FILE]` | save the VM screen as PNG |
| `./try.sh ssh [COMMAND]` | shell in the VM |
| `./try.sh stop` | shut down and delete the VM |

Swipes go through a virtual touchpad inside the VM, because a host
touchpad cannot send multi-finger gestures into the QEMU window.
State is kept in `$WORK/try.env`.

## Benchmark

`bench.sh` boots one fresh VM per desktop (2 GB, 2 CPUs), with the
same base packages, Openbox and LightDM autologin, waits `SETTLE`
seconds after login and takes `SAMPLES` memory samples. It writes
`report.md` (median RAM used, session PSS, Xorg PSS, process counts,
disk added, biggest processes) and a screenshot per desktop to
`$WORK/bench-<date>/`. Desktops: `gooseberry` (Cocon and the Gooseberry
packages, as users install them), `gnome` (`gnome-core`, GNOME on
Wayland), `kde` (`kde-plasma-desktop`, Plasma on Wayland), `xfce`
(`xfce4`), `cocon`, `lxqt`, `lxqt-core`.

### Where the published numbers come from

"RAM used" is the whole system: MemTotal minus MemAvailable. "Desktop
session" is the PSS of all the user's processes plus the X server (for
GNOME, Xwayland runs as the user and is included; the X server of the
login manager, 45 MiB in the "Xorg PSS" column, is not). All runs used
`MEM=4096 SETTLE=120`: 4 GiB, 2 CPUs, no 3D acceleration, the median of 5
samples 10 seconds apart.

| Published in | Run | Gooseberry | GNOME 48 |
|---|---|---|---|
| 0.6.4 press release, email, Reddit | 2026-12-22 (`bench-20261222-153955`, 0.6.4 packages) | 506 MiB used, session 113 + 80 = 193 MiB | 982 MiB used, session 635 MiB |
| website until 1 January 2027 | 2026-12-26 (`bench-20261226-*`) | 500 MiB used, session 113 + 80 = 193 MiB | 984 MiB used, session 631 MiB |
| website, 0.7 press release and posts | 2027-01-01, two runs (`bench-20270101-180514`, `bench-20270101-191001`, 0.7.1 packages); the less favorable one for Gooseberry is published | 478 and **483** MiB used, session 106 + 84 = 190 and 107 + 84 = **191** MiB | **973** and 984 MiB used, session **622** and 659 MiB |

"RAM used" depends on the size of the VM: compare it only between runs
with the same `MEM`. The samples of one run vary by about 15 MiB too.
These VMs start from Debian's cloud image and install the packages with
apt; they are not installs from the Gooseberry ISO.

`fm-bench.sh` boots one Gooseberry VM, installs the file managers
(Cocon Files, Thunar, PCManFM, PCManFM-Qt, Caja, Nemo, Nautilus,
Dolphin) and measures, in the same session, the disk space each one
needs alone, the time to its first window (cold and warm), and the PSS
of the processes it starts and of the whole session. A screenshot of
each is kept.

## Results

Each run writes `$WORK/results-<date>/`:

- `report.txt`: one PASS/FAIL line per check
- `*.png`: screenshots (greeter, desktop, dock and its crop, terminal,
  trash, polkit dialog, cocon-su, lock screen, greeter after logout)
- `run.log`, `apt.log`, `serial.log`, `cocon-dm.journal`, `session.log`

Disk use: about 0.5 GB for the cached image, plus about 3 GB per run.
The run disk is deleted at the end, unless `KEEP=1`.
