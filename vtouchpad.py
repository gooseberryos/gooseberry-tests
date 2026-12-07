#!/usr/bin/python3
"""Virtual multi-touch touchpad for the VM tests (uinput, needs root).

Creates a clickpad that libinput sees as a real touchpad (multi-touch
slots, resolution, BTN_TOOL_* finger counts), then reads commands, one
per line, from a FIFO (reopened after each writer):

  tap                        one-finger tap
  swipe N DX DY [STEPS]      N fingers (1-4) move DX, DY touchpad units
  quit                       remove the device

Usage: vtouchpad.py FIFO      (the FIFO is created if missing)
Needs python3-evdev.
"""
import os
import sys
import time

from evdev import AbsInfo, UInput, ecodes as e

W, H, RES = 1200, 800, 12          # units, units per mm: a 100 x 66 mm pad
TOOLS = {1: e.BTN_TOOL_FINGER, 2: e.BTN_TOOL_DOUBLETAP,
         3: e.BTN_TOOL_TRIPLETAP, 4: e.BTN_TOOL_QUADTAP}


def device():
    cap = {
        e.EV_KEY: [e.BTN_LEFT, e.BTN_TOUCH] + list(TOOLS.values()),
        e.EV_ABS: [
            (e.ABS_X, AbsInfo(0, 0, W, 0, 0, RES)),
            (e.ABS_Y, AbsInfo(0, 0, H, 0, 0, RES)),
            (e.ABS_MT_SLOT, AbsInfo(0, 0, 4, 0, 0, 0)),
            (e.ABS_MT_TRACKING_ID, AbsInfo(0, 0, 65535, 0, 0, 0)),
            (e.ABS_MT_POSITION_X, AbsInfo(0, 0, W, 0, 0, RES)),
            (e.ABS_MT_POSITION_Y, AbsInfo(0, 0, H, 0, 0, RES)),
        ],
    }
    return UInput(cap, name="Gooseberry Virtual Touchpad", vendor=0x1d6b,
                  product=0x0100, version=1,
                  input_props=[e.INPUT_PROP_POINTER, e.INPUT_PROP_BUTTONPAD])


class Pad:
    def __init__(self, ui):
        self.ui = ui
        self.tid = 100

    def frame(self, points, tool_down=None):
        """points: list of (x, y) for slots 0..n-1, None lifts a slot"""
        ui = self.ui
        for slot, p in enumerate(points):
            ui.write(e.EV_ABS, e.ABS_MT_SLOT, slot)
            if p is None:
                ui.write(e.EV_ABS, e.ABS_MT_TRACKING_ID, -1)
            else:
                ui.write(e.EV_ABS, e.ABS_MT_POSITION_X, int(p[0]))
                ui.write(e.EV_ABS, e.ABS_MT_POSITION_Y, int(p[1]))
        first = next((p for p in points if p is not None), None)
        if first:
            ui.write(e.EV_ABS, e.ABS_X, int(first[0]))
            ui.write(e.EV_ABS, e.ABS_Y, int(first[1]))
        if tool_down is not None:
            n, down = tool_down
            ui.write(e.EV_KEY, e.BTN_TOUCH, int(down))
            ui.write(e.EV_KEY, TOOLS[n], int(down))
        ui.syn()

    def down(self, points):
        ui = self.ui
        for slot, _ in enumerate(points):
            ui.write(e.EV_ABS, e.ABS_MT_SLOT, slot)
            self.tid += 1
            ui.write(e.EV_ABS, e.ABS_MT_TRACKING_ID, self.tid)
        self.frame(points, (len(points), True))

    def up(self, n):
        self.frame([None] * n, (n, False))

    def tap(self):
        p = [(W / 2, H / 2)]
        self.down(p)
        time.sleep(0.04)
        self.up(1)

    def swipe(self, n, dx, dy, steps=24):
        gap = W / 8
        start = [(W / 2 - gap * (n - 1) / 2 + gap * i, H / 2) for i in range(n)]
        self.down(start)
        time.sleep(0.03)
        for s in range(1, steps + 1):
            f = s / steps
            self.frame([(x + dx * f, y + dy * f) for x, y in start])
            time.sleep(0.012)
        time.sleep(0.03)
        self.up(n)


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    fifo = sys.argv[1]
    if not os.path.exists(fifo):
        os.mkfifo(fifo, 0o666)
    os.chmod(fifo, 0o666)
    pad = Pad(device())
    print("ready", flush=True)
    while True:
        with open(fifo) as f:
            for line in f:
                w = line.split()
                if not w:
                    continue
                if w[0] == "quit":
                    pad.ui.close()
                    return 0
                if w[0] == "tap":
                    pad.tap()
                elif w[0] == "swipe":
                    n, dx, dy = int(w[1]), float(w[2]), float(w[3])
                    pad.swipe(n, dx, dy, int(w[4]) if len(w) > 4 else 24)
                print("done", line.strip(), flush=True)


if __name__ == "__main__":
    sys.exit(main())
