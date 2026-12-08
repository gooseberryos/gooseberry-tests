#!/usr/bin/env python3
"""Sample pictures for the home page screenshots (site-shots.sh).

  site-pictures.py OUTDIR

Draws six flat landscape illustrations (sky gradient, sun, layered
hills) so the Files and Image Viewer windows in the screenshots show
real content. All original; nothing is downloaded. Needs python3-pil.
"""
import math
import os
import random
import sys

from PIL import Image, ImageDraw, ImageFilter

W, H = 1600, 1000

# name: sky top, sky bottom, sun, hills (back to front)
SCENES = {
    'meadow': ('#bfe3f2', '#f4f1d8', '#fff6c8',
            ['#a9cf9a', '#7fb46c', '#55a845', '#2f7432']),
    'hills': ('#2b3a67', '#f29e6d', '#ffd9a0',
            ['#7a5a7e', '#5a4468', '#3d3150', '#241f36']),
    'lake': ('#f7c8b8', '#fbe8d0', '#fff3e0',
            ['#c9a9b9', '#9f8aa8', '#6f6a91', '#46507a']),
    'pines': ('#d7ecef', '#eef6ee', '#ffffff',
            ['#9cc3b4', '#6c9f8c', '#3f7a66', '#1f4d40']),
    'desert': ('#3e2c5a', '#f0a35e', '#ffe2a8',
            ['#c7774d', '#a65a3d', '#7a3f31', '#4a2726']),
    'night': ('#0b1530', '#25406b', '#f4f1e6',
            ['#1f3355', '#182844', '#111d33', '#0a1222']),
}


def rgb(c):
    c = c.lstrip('#')
    return tuple(int(c[i:i + 2], 16) for i in (0, 2, 4))


def mix(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def draw(name, top, bottom, sun, hills, seed):
    rnd = random.Random(seed)
    im = Image.new('RGB', (W, H))
    d = ImageDraw.Draw(im)
    top, bottom = rgb(top), rgb(bottom)
    for y in range(H):
        d.line([(0, y), (W, y)], fill=mix(top, bottom, min(1, y / (H * 0.75))))
    if name == 'night':
        for _ in range(260):
            x, y = rnd.randrange(W), rnd.randrange(int(H * 0.6))
            r = rnd.choice((1, 1, 1, 2))
            d.ellipse([x - r, y - r, x + r, y + r], fill=mix(rgb(sun), top, rnd.random() * 0.5))
    # sun with a soft glow
    sx, sy, sr = rnd.randint(int(W * 0.25), int(W * 0.75)), rnd.randint(int(H * 0.2), int(H * 0.4)), 70
    glow = Image.new('L', (W, H), 0)
    ImageDraw.Draw(glow).ellipse([sx - sr * 3, sy - sr * 3, sx + sr * 3, sy + sr * 3], fill=110)
    glow = glow.filter(ImageFilter.GaussianBlur(90))
    im = Image.composite(Image.new('RGB', (W, H), rgb(sun)), im, glow)
    d = ImageDraw.Draw(im)
    d.ellipse([sx - sr, sy - sr, sx + sr, sy + sr], fill=rgb(sun))
    # hills, back to front
    n = len(hills)
    for i, c in enumerate(hills):
        base = H * (0.5 + 0.12 * i)
        amp = H * (0.07 + 0.02 * i)
        f1, f2 = rnd.uniform(1.0, 2.2), rnd.uniform(2.5, 4.5)
        p1, p2 = rnd.uniform(0, math.tau), rnd.uniform(0, math.tau)
        pts = [(0, H)]
        for x in range(0, W + 8, 8):
            t = x / W * math.tau
            y = base - amp * (0.7 * math.sin(f1 * t + p1) + 0.3 * math.sin(f2 * t + p2))
            pts.append((x, y))
        pts.append((W, H))
        d.polygon(pts, fill=rgb(c))
        if name == 'pines' and i >= n - 2:
            for _ in range(40 if i == n - 1 else 25):
                x = rnd.randrange(W)
                t = x / W * math.tau
                y = base - amp * (0.7 * math.sin(f1 * t + p1) + 0.3 * math.sin(f2 * t + p2))
                h = rnd.randint(60, 130) * (1.3 if i == n - 1 else 1)
                d.polygon([(x, y - h), (x - h * 0.22, y + 6), (x + h * 0.22, y + 6)], fill=rgb(c))
    return im


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else '.'
    os.makedirs(out, exist_ok=True)
    for i, (name, (top, bottom, sun, hills)) in enumerate(SCENES.items()):
        draw(name, top, bottom, sun, hills, seed=i + 7).save(
            os.path.join(out, name + '.jpg'), quality=90)
    print('%d pictures in %s' % (len(SCENES), out))


if __name__ == '__main__':
    main()
