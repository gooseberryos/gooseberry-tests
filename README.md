# Cocon VM test

`run.sh` tests the Cocon Debian package in a throwaway KVM virtual machine.
It changes nothing on the host and needs no root.

```sh
./run.sh                      # newest ../cocon/dist/cocon_*_amd64.deb
./run.sh path/to/cocon.deb    # a given package
GUI=1 ./run.sh                # watch the VM screen while it runs
KEEP=1 ./run.sh               # leave the VM running afterwards
```

The exit status is 0 when every check passes.

```sh
./run.sh --desktop            # Cocon plus the Gooseberry packages, 2 GB VM
./bench.sh                    # idle memory: cocon, lxqt, lxqt-core
```

## What it does

1. Downloads the Debian 13 generic cloud image once, checks its SHA512
   sum and caches it in `$WORK` (default `/var/tmp/gooseberry-vm`).
2. Boots a fresh copy-on-write disk with KVM. cloud-init gets its
   settings from a small local HTTP server: user `tester`, password
   `cocontest1`, in group `sudo`, plus an SSH key for the script.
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

## Benchmark

`bench.sh` boots one fresh VM per desktop (2 GB, 2 CPUs), with the
same base packages, Openbox and LightDM autologin, waits `SETTLE`
seconds after login and takes `SAMPLES` memory samples. It writes
`report.md` (median RAM used, session PSS, Xorg PSS, process counts,
disk added, biggest processes) and a screenshot per desktop to
`$WORK/bench-<date>/`.

## Results

Each run writes `$WORK/results-<date>/`:

- `report.txt`: one PASS/FAIL line per check
- `*.png`: screenshots (greeter, desktop, dock and its crop, terminal,
  trash, polkit dialog, cocon-su, lock screen, greeter after logout)
- `run.log`, `apt.log`, `serial.log`, `cocon-dm.journal`, `session.log`

Disk use: about 0.5 GB for the cached image, plus about 3 GB per run.
The run disk is deleted at the end, unless `KEEP=1`.
