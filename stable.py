#!/usr/bin/env python3
"""Check that a window opens in one step: no content shift while it shows.

  stable.py DIR

Reads the frames of record.py (DIR/f-*.ppm, DIR/times.txt). The last
frame is the settled result. The window has appeared once a frame differs
from the first frame by more than 20 % of its pixels. After that, the
screen may fade or draw towards the settled result, but it must never
hold still (0.1 s or more) in a layout that differs from it by more than
1 %: that is a visible intermediate layout, such as tiles drawn in fewer
columns and then moved. Exit status 0 = stable, 1 = shift, 2 = nothing
opened.
"""
import os
import sys

from PIL import Image, ImageChops

SMALL = (320, 200)


def load(path):
    return Image.open(path).convert('RGB').resize(SMALL)


def changed(a, b):
    # largest channel difference per pixel: the dash and a light wallpaper
    # differ by only a few grey levels
    r, g, b2 = ImageChops.difference(a, b).split()
    m = ImageChops.lighter(ImageChops.lighter(r, g), b2)
    d = m.point(lambda v: 255 if v > 6 else 0)
    return sum(d.histogram()[255:]) / (a.width * a.height), d.getbbox()


def main():
    d = sys.argv[1]
    files = sorted(f for f in os.listdir(d) if f.startswith('f-') and f.endswith('.ppm'))
    times = [float(x) for x in open(os.path.join(d, 'times.txt'))][:len(files)]
    frames = [load(os.path.join(d, f)) for f in files]
    first, final = frames[0], frames[-1]
    opened = next((i for i, im in enumerate(frames) if changed(first, im)[0] > 0.20), None)
    if opened is None:
        print('nothing opened')
        return 2
    print(f'window appeared at {files[opened]} (t={times[opened]:.2f}s)')
    shifts = []
    i = opened
    while i < len(frames):
        j = i
        while j + 1 < len(frames) and changed(frames[j], frames[j + 1])[0] < 0.0005:
            j += 1
        held = times[j] - times[i]
        off, box = changed(frames[i], final)
        if held >= 0.1 and off > 0.01:
            shifts.append((files[i], times[i], held, off, box))
        i = j + 1
    if shifts:
        for f, t, held, off, box in shifts:
            # box in the 320x200 thumbnail
            print(f'shift: {f} t={t:.2f}s held {held:.2f}s, {off * 100:.1f}% off the final layout, box {box}')
        return 1
    print('stable: the window opened straight into its final layout')
    return 0


if __name__ == '__main__':
    sys.exit(main())
