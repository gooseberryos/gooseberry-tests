#!/usr/bin/env python3
"""Check a boot recorded as screenshots (frame-NNNN.png, in time order).

  bootframes.py DIR

Each frame is classified:
  grub     the themed GRUB menu: the green highlight of the first entry
           spans the middle of the screen at about 0.36 of its height
  splash   the Gooseberry Plymouth boot splash: black screen, green logo
           in the middle, the progress bar track below it
  logo     the logo without the progress bar (shutdown or reboot splash)
  fade     the splash fading in from black: a faint logo or bar, nothing
           lit outside the splash's middle area
  black    an all-black screen
  console  a dark screen with some text (GRUB, kernel or systemd messages)
  greeter  a light screen (the login screen)
  xfade    the login screen fading in over the splash (or over black):
           a mix of a splash frame and the last frame
  other    anything else

The boot splash must show, and from its first frame on the screen may
only go splash -> greeter: no black or console frame in between. When
the GRUB menu shows (GRUB=1 in the environment: it must), the frames
between it and the splash may only be black or the splash fading in: no
"Loading Linux" or other text. The
first frame after the last splash frame must be the greeter (X keeps the
splash image until the greeter draws over it).

After the splash (and any allowed black frames) the login screen may
fade in: such frames are a mix of the splash and the final login screen
(the recording's last frame) and count as part of the hand-over.

MAX_BLACK (environment, default 0): black frames allowed right after the
splash. Xorg keeps the splash image only with glamor (GPU acceleration);
without it (VM display adapters) the screen is black until the greeter
draws, so the VM test allows one frame (half a second) then.

The logo breathes (its opacity eases between 100 % and 35 %): with at
least 4 splash frames, the brightest logo must be 1.3 times as bright as
the dimmest one, else the splash is reported as static (exit 2).

Prints one line per finding and "first=N last=N next=N" for the frames
to keep; exit status 0 = good, 1 = splash missing, 2 = glitch.
"""
import os
import sys

from PIL import Image

W, H = 320, 200
BRIGHT = {}


def classify(path):
    im = Image.open(path).convert('RGB').resize((W, H))
    px = im.load()
    dark = 0
    for y in range(0, H, 2):
        for x in range(0, W, 2):
            r, g, b = px[x, y]
            if r + g + b < 60:
                dark += 1
    dark_ratio = dark / ((W // 2) * (H // 2))

    # the logo: greenish pixels around (0.5, 0.45); at its dimmest (35 %
    # opacity) the green is about 60. Also its brightness (sum of green).
    green = 0
    glow = 0
    for y in range(int(H * 0.33), int(H * 0.55)):
        for x in range(int(W * 0.42), int(W * 0.58)):
            r, g, b = px[x, y]
            if g > 40 and g > r + 12 and g > b + 12:
                green += 1
                glow += g
    BRIGHT[path] = glow
    # the progress bar row at 0.56: track #33393f and fill #d6dce1, both grey
    bar = 0
    y0 = int(H * 0.56)
    for y in range(y0 - 2, y0 + 3):
        for x in range(int(W * 0.45), int(W * 0.55)):
            r, g, b = px[x, y]
            if 35 < r < 240 and abs(r - g) < 14 and abs(g - b) < 14:
                bar += 1

    # the GRUB menu highlight, left of the logo column (the splash has
    # nothing there)
    hl = 0
    for y in range(int(H * 0.34), int(H * 0.47)):
        for x in range(int(W * 0.28), int(W * 0.38)):
            r, g, b = px[x, y]
            if g > 70 and g > r + 15 and g > b + 15:
                hl += 1
    if hl > 40:
        return 'grub'
    if dark_ratio > 0.9 and green > 40:
        return 'splash' if bar >= 6 else 'logo'
    if dark_ratio > 0.995:
        return 'black'
    # the fade-in: everything lit is dim and inside the logo and bar area
    lit = [(x, y) for y in range(0, H, 2) for x in range(0, W, 2) if sum(px[x, y]) >= 60]
    if dark_ratio > 0.9 and all(W * 0.35 <= x <= W * 0.65 and H * 0.25 <= y <= H * 0.62
                                and max(px[x, y]) < 120 for x, y in lit):
        return 'fade'
    if dark_ratio > 0.9:
        return 'console'
    if dark_ratio < 0.3:
        return 'greeter'
    return 'other'


def gray(path):
    im = Image.open(path).convert('L').resize((80, 50))
    return list(im.getdata())


def mix_of(f, g, sp):
    """Fit f = a*g + c*sp (least squares); return (a, c, mean error)."""
    gg = sum(x * x for x in g)
    ss = sum(x * x for x in sp)
    gs = sum(x * y for x, y in zip(g, sp))
    fg = sum(x * y for x, y in zip(f, g))
    fs = sum(x * y for x, y in zip(f, sp))
    det = gg * ss - gs * gs
    if det == 0:
        return 0, 0, 255
    a = (fg * ss - fs * gs) / det
    c = (fs * gg - fg * gs) / det
    err = sum(abs(x - a * y - c * z) for x, y, z in zip(f, g, sp)) / len(f)
    return a, c, err


def mark_crossfade(d, frames, kinds):
    """Relabel the login screen's fade-in frames 'xfade' (see above)."""
    if len(kinds) < 3 or kinds[-1] not in ('greeter', 'other'):
        return
    sp = [i for i, k in enumerate(kinds) if k == 'splash'][:5]
    if not sp:
        return
    g = gray(os.path.join(d, frames[-1]))
    shots = [gray(os.path.join(d, frames[i])) for i in sp]
    s = [sum(v) / len(v) for v in zip(*shots)]
    for i in range(sp[0] + 1, len(kinds) - 1):
        if kinds[i] in ('black', 'bad', 'greeter', 'grub'):
            continue
        a, c, err = mix_of(gray(os.path.join(d, frames[i])), g, s)
        if 0.03 < a < 0.97 and -0.05 < c < 1.05 and err < 4:
            kinds[i] = 'xfade'


def main():
    d = sys.argv[1]
    frames = sorted(f for f in os.listdir(d) if f.startswith('frame-') and f.endswith('.png'))
    kinds = []
    for f in frames:
        try:
            kinds.append(classify(os.path.join(d, f)))
        except Exception:      # a frame written while QEMU was stopping
            kinds.append('bad')
    mark_crossfade(d, frames, kinds)
    print('frames:', ' '.join(k[0] for k in kinds))
    splash = [i for i, k in enumerate(kinds) if k == 'splash']
    if not splash:
        print('no boot splash frame')
        return 1
    first, last = splash[0], splash[-1]
    grub = [i for i, k in enumerate(kinds[:first]) if k == 'grub']
    if os.environ.get('GRUB') == '1':
        if not grub:
            print('no GRUB menu frame before the splash')
            return 2
        g = grub[-1]
        print(f'grub={g}')
        text = [i for i in range(g + 1, first) if kinds[i] not in ('black', 'fade', 'bad')]
        if text:
            print('not black between GRUB and the splash: '
                  + ', '.join(f'{frames[i]} ({kinds[i]})' for i in text))
            return 2
    nxt = last + 1 if last + 1 < len(kinds) else last
    bad = [i for i in range(first, last + 1) if kinds[i] not in ('splash', 'logo', 'bad')]
    after = kinds[nxt] if nxt != last else 'none'
    print(f'first={first} last={last} next={nxt}')
    print(f'{len(splash)} splash frames; frame after the splash: {after}')
    logo = [BRIGHT.get(os.path.join(d, frames[i]), 0) for i in range(first, last + 1)
            if kinds[i] in ('splash', 'logo')]
    if len(logo) >= 4 and min(logo) > 0:
        ratio = max(logo) / min(logo)
        print(f'logo brightness max/min {ratio:.2f} over {len(logo)} frames')
        if ratio < 1.3:
            print('the logo does not breathe (static splash)')
            return 2
    if bad:
        print('not splash between splash frames: ' + ', '.join(f'{frames[i]} ({kinds[i]})' for i in bad))
        return 2
    if after == 'console':
        print(f'console frame after the splash: {frames[nxt]}')
        return 2
    i = nxt
    allowed = int(os.environ.get('MAX_BLACK', '0'))
    blacks = 0
    while i < len(kinds) and kinds[i] == 'black':
        blacks += 1
        i += 1
    if i < len(kinds) and kinds[i] == 'console':
        print(f'console frame after the splash: {frames[i]}')
        return 2
    fades = 0
    while i < len(kinds) and kinds[i] == 'xfade':
        fades += 1
        i += 1
    if i < len(kinds) and kinds[i] not in ('greeter', 'other', 'bad'):
        print(f'{kinds[i]} frame after the splash: {frames[i]}')
        return 2
    if blacks > allowed:
        print(f'{blacks} black frames after the splash (allowed {allowed}): {frames[nxt]}')
        return 2
    if blacks:
        print(f'{blacks} black frame(s) after the splash, allowed without glamor')
    if fades:
        print(f'{fades} frame(s) of the login screen fading in')
    return 0


if __name__ == '__main__':
    sys.exit(main())
