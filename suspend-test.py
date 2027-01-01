#!/usr/bin/env python3
"""The screen is locked before every suspend, in a VM that really suspends.

Usage: ./suspend-test.py NEW_COCON.deb [NEW_GOOSEBERRY_BASE.deb]

Boots the installed system of the last iso-test.sh run ($WORK/installed)
through an overlay, suspends it (S3) in every way a user can, wakes it and
looks for the lock. First with the Cocon that is installed, to show what it
does, then with NEW_COCON.deb. With NEW_GOOSEBERRY_BASE.deb also the
Bluetooth hook for HP laptops, on a made-up /sys. Results in $WORK/suspend-results-STAMP.
"""
import json, os, shutil, socket, subprocess as sp, sys, time

DEB = os.path.abspath(sys.argv[1])
BASE = os.path.abspath(sys.argv[2]) if len(sys.argv) > 2 else None
WORK = os.environ.get("WORK", "/var/tmp/gooseberry-vm")
I = WORK + "/installed"
ENV = dict(l.strip().split("=", 1) for l in open(I + "/env") if "=" in l)
USER, PW = ENV["USER_NAME"], ENV["USER_PASS"]
STAMP = time.strftime("%Y%m%d-%H%M%S")
RUN, OUT = f"{WORK}/suspend-{STAMP}", f"{WORK}/suspend-results-{STAMP}"
os.makedirs(RUN); os.makedirs(OUT)
HERE = os.path.dirname(os.path.abspath(__file__))
rep, bad = open(OUT + "/report.txt", "w"), 0


def say(ok, name, more=""):
    global bad
    bad += not ok
    l = ("PASS  " if ok else "FAIL  ") + name + (f"  ({more})" if more else "")
    print(l, flush=True); rep.write(l + "\n"); rep.flush()


def note(t):
    print(t, flush=True); rep.write(t + "\n")


shutil.copy(I + "/id_ed25519", RUN + "/key"); os.chmod(RUN + "/key", 0o600)
sp.run(["qemu-img", "create", "-q", "-f", "qcow2", "-F", "qcow2", "-b", I + "/disk.qcow2", RUN + "/disk.qcow2"], check=True)
with socket.socket() as so:
    so.bind(("127.0.0.1", 0)); PORT = so.getsockname()[1]
fw = []
if os.path.exists(I + "/ovmf-vars.fd"):
    shutil.copy(I + "/ovmf-vars.fd", RUN + "/vars.fd")
    sec = ENV.get("SECBOOT") == "1"
    if sec:
        fw = ["-machine", "q35,smm=on", "-global", "driver=cfi.pflash01,property=secure,value=on"]
    code = "/usr/share/OVMF/OVMF_CODE_4M" + (".secboot.fd" if sec else ".fd")
    fw += ["-drive", "if=pflash,format=raw,readonly=on,file=" + code, "-drive", f"if=pflash,format=raw,file={RUN}/vars.fd"]
vm = sp.Popen(["qemu-system-x86_64", "-name", "suspend-test", "-enable-kvm", "-cpu", "host", "-m", os.environ.get("MEM", "2048"), "-smp", "2",
               *fw, "-drive", f"file={RUN}/disk.qcow2,if=virtio,format=qcow2",
               "-nic", f"user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:{PORT}-:22",
               "-vga", "none", "-device", "VGA,edid=on,xres=1280,yres=800", "-usb", "-device", "usb-tablet", "-display", "none",
               "-global", "ICH9-LPC.disable_s3=0", "-global", "PIIX4_PM.disable_s3=0",
               "-qmp", f"unix:{RUN}/q.sock,server=on,wait=off", "-qmp", f"unix:{RUN}/q2.sock,server=on,wait=off"])


def wait(s, f, step=.5):
    end = time.time() + s
    while time.time() < end:
        v = f()
        if v: return v
        time.sleep(step)
    return None


def qmp(cmd, **a):
    c = socket.socket(socket.AF_UNIX); c.connect(RUN + "/q2.sock"); f = c.makefile("rw"); f.readline()
    for m in ({"execute": "qmp_capabilities"}, {"execute": cmd, "arguments": a}):
        f.write(json.dumps(m) + "\n"); f.flush()
        while True:
            r = json.loads(f.readline())
            if "return" in r or "error" in r: break
    c.close()
    return r.get("return")


def typ(t): sp.run(["python3", HERE + "/qmp.py", RUN + "/q.sock", "type", t], stdout=sp.DEVNULL)


def shot(n): qmp("screendump", filename=f"{OUT}/{n}.png", format="png")


def sh(cmd, t=25, inp=None):
    try:
        r = sp.run(["ssh", "-i", RUN + "/key", "-p", str(PORT), "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
                    "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=4", "-o", "BatchMode=yes", f"{USER}@127.0.0.1", cmd],
                   capture_output=True, text=True, timeout=t, input=inp)
        return r.stdout.strip() if r.returncode == 0 else None
    except sp.TimeoutExpired:
        return None


SESS = 'p=$(pgrep -nx cocon-panel); while IFS= read -r -d "" v; do case "$v" in DISPLAY=*|XAUTHORITY=*|DBUS_SESSION_BUS_ADDRESS=*|XDG_*|PATH=*) export "$v";; esac; done < /proc/$p/environ; '
def vx(c, **k): return sh("bash -c " + sp.list2cmdline([]) + "'" + (SESS + c).replace("'", "'\\''") + "'", **k)
def root(c, **k): return sh(f"echo {PW} | sudo -S -p '' sh -c '" + c.replace("'", "'\\''") + "'", **k)
def locks(): return int(sh("pgrep -xc cocon-lock || true") or 0)
def status(): return (qmp("query-status") or {}).get("status")


def suspend_wake(how, name):
    """HOW starts the suspend; True when the VM slept and is back"""
    how()
    slept = wait(25, lambda: status() == "suspended", .2)
    if not slept: return False
    time.sleep(1.5); qmp("system_wakeup")
    wait(10, lambda: status() == "running", .1)
    time.sleep(.7); shot(name + "-awake")
    return bool(wait(40, lambda: sh("true") is not None))


def unlock():
    typ(PW + "\\n"); return wait(8, lambda: locks() == 0) is not None


LID = r'''
import fcntl, os, struct, sys, time
f = os.open("/dev/uinput", os.O_WRONLY)
for req, v in ((0x40045564, 5), (0x4004556d, 0)): fcntl.ioctl(f, req, v)   # EV_SW, SW_LID
os.write(f, struct.pack("80sHHHHI", b"Test lid", 0x19, 1, 1, 1, 0) + bytes(4 * 64 * 4))
fcntl.ioctl(f, 0x5501)
def lid(v):
    os.write(f, struct.pack("llHHi", 0, 0, 5, 0, v) + struct.pack("llHHi", 0, 0, 0, 0, 0))
time.sleep(4); lid(1); time.sleep(8); lid(0); time.sleep(600)
'''


# start of cocon-lock and of the sleep, both in seconds awake since boot
ORDER = r'''
import json, subprocess as sp, sys
pid = sp.check_output(["pgrep", "-ox", "cocon-lock"], text=True).strip()
start = int(open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()[19]) / 100 - float(sys.argv[1])
j = sp.check_output(["journalctl", "-b", "-u", "systemd-suspend.service", "-o", "json"], text=True)
e = [x for x in map(json.loads, j.splitlines()) if "Performing sleep" in str(x.get("MESSAGE"))][-1]
print(round(start, 2), round(int(e["__MONOTONIC_TIMESTAMP"]) / 1e6, 2))
'''


# a made-up /sys of an HP laptop: "status" is a pipe, so a read of it shows
HP = r'''set -e
d=/var/tmp/hpsys; rm -rf $d; mkdir -p $d/class/dmi/id $d/class/bluetooth $d/bus/acpi/devices/HPQ6001:00
echo HP > $d/class/dmi/id/sys_vendor; [ "$1" = 1 ] && mkdir $d/class/bluetooth/hci0
mkfifo $d/bus/acpi/devices/HPQ6001:00/status
mkdir -p /run/systemd/system/systemd-suspend.service.d
printf "[Service]\\nEnvironment=SYS=$d\\n" > /run/systemd/system/systemd-suspend.service.d/hp.conf
systemctl daemon-reload
systemctl stop hpread 2>/dev/null || true
systemd-run -q --unit=hpread sh -c "echo 15 > $d/bus/acpi/devices/HPQ6001:00/status; cat /proc/uptime > $d/read"
'''


def hp(bt):
    sh("cat > /tmp/hp.sh", inp=HP)
    return root(f"sh /tmp/hp.sh {bt} && echo ok") == "ok"


def lid():
    time.sleep(32)     # logind ignores the lid for 30 s after a wake (HoldoffTimeoutSec)
    sh("cat > /tmp/lid.py", inp=LID)
    root("modprobe uinput; setsid python3 /tmp/lid.py >/tmp/lid.log 2>&1 </dev/null &")


def dialog():
    """Suspend as the power dialog does, started by the application menu: a
    program started over ssh is in another session, which may not suspend"""
    sh("mkdir -p ~/.local/share/applications; printf '[Desktop Entry]\\nType=Application\\nName=Zzsuspend\\nExec=cocon-logout suspend\\n' > ~/.local/share/applications/zzsuspend.desktop")
    time.sleep(3); vx("cocon-dash --toggle-apps"); time.sleep(2); typ("zzsuspend"); time.sleep(1.5); shot("menu"); typ("\\n")


def ask(): root("systemd-run -q --on-active=1 --timer-property=AccuracySec=100ms systemctl suspend")


try:
    if ENV.get("LUKS_PASS"):
        time.sleep(25); typ(ENV["LUKS_PASS"] + "\\n")
    assert wait(180, lambda: sh("true") is not None), "no ssh"
    wait(60, lambda: sh("pgrep -f '[c]ocon-dm --greeter'")); time.sleep(3)
    def login():
        typ(PW + "\\n")
        ok = wait(60, lambda: sh("pgrep -x cocon-panel && pgrep -x cocon-lock-watc"))
        time.sleep(5); return bool(ok)
    say(login(), "the user is logged in")
    vx("pkill -x cocon-welcome; pkill -f gooseberry-welcome; true")
    note("-- installed: " + str(sh("dpkg-query -W -f '${Version}' cocon")))
    ok = suspend_wake(ask, "old-ask")
    note(f"   asked from a terminal: slept {ok}, locked {locks() > 0}")
    if locks(): unlock()
    ok = suspend_wake(lid, "old-lid")
    note(f"   lid closed: slept {ok}, locked {locks() > 0}")
    root("pkill -f /tmp/lid.py")
    if locks(): unlock()

    ok = suspend_wake(dialog, "old-dialog")
    note(f"   power dialog: slept {ok}, locked {locks() > 0}")
    if locks(): unlock()
    note("   the same over ssh says: " + str(vx("systemctl suspend 2>&1; true")))
    time.sleep(3)
    if status() == "suspended": qmp("system_wakeup"); time.sleep(3)

    sp.run(["scp", "-q", "-i", RUN + "/key", "-P", str(PORT), "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR", DEB, f"{USER}@127.0.0.1:/tmp/new.deb"], check=True)
    say(root("dpkg -i /tmp/new.deb >/tmp/dpkg.log 2>&1 && echo ok", t=90) == "ok", "the new package installs")
    note("-- installed: " + str(sh("dpkg-query -W -f '${Version}' cocon")))
    sid = sh("loginctl list-sessions --no-legend | awk '$4==\"seat0\" && $3==\"" + USER + "\" {print $1}'")
    root(f"loginctl terminate-session {sid}"); time.sleep(3)
    wait(60, lambda: sh("pgrep -f '[c]ocon-dm --greeter'")); time.sleep(5)
    say(login(), "logged in again")
    vx("pkill -x cocon-welcome; pkill -f gooseberry-welcome; true")
    held = lambda: "Lock the screen" in (sh("systemd-inhibit --list --no-pager") or "")
    say(held(), "logind waits for the lock (delay inhibitor)")
    say(locks() == 0, "not locked before")
    for n in (1, 2):
        off = sh("python3 -c 'import time; print(time.clock_gettime(7) - time.clock_gettime(1))'")
        say(suspend_wake(ask, f"ask{n}"), f"suspend asked from a terminal, {n}: sleeps and wakes")
        say(locks() > 0, f"suspend asked from a terminal, {n}: locked")
        # the lock was there before the kernel slept
        sh("cat > /tmp/order.py", inp=ORDER)
        a = (root(f"python3 /tmp/order.py {off}") or "").split()      # root: the journal
        say(len(a) == 2 and float(a[0]) < float(a[1]), "  the lock started before the sleep", "lock / sleep, s: " + " / ".join(a))
        say(unlock(), "  one password unlocks")
        say(bool(wait(5, held)), "  ready for the next suspend")
    say(suspend_wake(lid, "lid"), "lid closed: sleeps, wakes when opened")
    say(locks() > 0, "lid closed: locked"); root("pkill -f /tmp/lid.py")
    say(unlock(), "  one password unlocks")
    say(suspend_wake(dialog, "dialog"), "Suspend of the power dialog: sleeps and wakes")
    say(locks() > 0, "Suspend of the power dialog: locked")
    say(unlock(), "  one password unlocks"); time.sleep(1)
    say(locks() == 0, "  and no second lock follows")
    vx("setsid cocon-lock >/dev/null 2>&1 </dev/null & sleep 2")
    say(locks() > 0 and suspend_wake(ask, "locked"), "locked with Super+L first: sleeps and wakes")
    say(locks() > 0, "  still locked"); say(unlock(), "  one password unlocks"); time.sleep(1)
    say(locks() == 0, "  and no second lock follows")
    vx("mkdir -p ~/.config/cocon; printf '[lock]\\nsuspend=false\\n' > ~/.config/cocon/lock.conf; sleep 1")
    say(suspend_wake(ask, "off"), "\"Lock before suspend\" off: sleeps and wakes")
    say(locks() == 0, "\"Lock before suspend\" off: not locked")
    vx("rm ~/.config/cocon/lock.conf")
    if BASE:
        sp.run(["scp", "-q", "-i", RUN + "/key", "-P", str(PORT), "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR", BASE, f"{USER}@127.0.0.1:/tmp/base.deb"], check=True)
        say(root("dpkg -i --force-depends /tmp/base.deb >/tmp/dpkg.log 2>&1 && echo ok", t=90) == "ok", "the new gooseberry-base installs", str(sh("dpkg-query -W -f '${Version}' gooseberry-base")))
        for bt, what in ((1, "Bluetooth on: the firmware is asked after the wake"), (0, "no Bluetooth before: left alone")):
            say(hp(bt), "HP firmware simulated"); say(root("test -e /var/tmp/hpsys/read && echo y || echo n") == "n", "  not read before the sleep")
            say(suspend_wake(ask, f"hp{bt}"), "  sleeps and wakes"); time.sleep(2)
            say(root("test -e /var/tmp/hpsys/read && echo y || echo n") == ("y" if bt else "n"), "HP, " + what)
            if locks(): unlock()
        root("rm -r /run/systemd/system/systemd-suspend.service.d; systemctl daemon-reload")
        say(suspend_wake(ask, "nohp") and root("test -e /run/gooseberry-hp-bluetooth && echo y || echo n") == "n", "another computer: nothing done")
        if locks(): unlock()
        say("gooseberry-hp-bluetooth" not in (root("journalctl -b -u systemd-suspend --no-pager") or ""), "no message from the hook")
    say(sh("pgrep -xc cocon-lock-watc") == "1", "one watcher runs")
    note("memory of the watcher: " + str(sh("awk '/^Pss:/{print $2\" kB\"}' /proc/$(pgrep -x cocon-lock-watc)/smaps_rollup")))
    say("segfault" not in (root("journalctl -k -b --no-pager") or "segfault"), "nothing crashed")
except Exception as e:
    say(False, "the test ran to the end", repr(e))
finally:
    try: shot("last")
    except Exception: pass
    vm.terminate(); vm.wait(); shutil.rmtree(RUN)
    print("Result:", "all passed" if not bad else f"{bad} failed", "-", OUT)
sys.exit(bool(bad))
