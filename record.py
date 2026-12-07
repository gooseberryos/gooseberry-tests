#!/usr/bin/env python3
"""Record the VM screen as fast as QMP allows.

  record.py SOCKET DIR SECONDS [FPS]

Writes DIR/f-NNNN.ppm (PPM: QEMU writes it fastest) and DIR/times.txt
(seconds since start per frame). FPS (default 25) caps the rate: each
full-size PPM frame takes about 3 MB. Start it, then trigger the action from
another process; compare frames with stable.py.
"""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from qmp import QMP  # noqa: E402


def main():
    sock, out, secs = sys.argv[1], sys.argv[2], float(sys.argv[3])
    step = 1.0 / float(sys.argv[4]) if len(sys.argv) > 4 else 1.0 / 25
    os.makedirs(out, exist_ok=True)
    q = QMP(sock)
    t0 = time.monotonic()
    n = 0
    with open(os.path.join(out, 'times.txt'), 'w') as times:
        while time.monotonic() - t0 < secs:
            due = t0 + n * step
            if time.monotonic() < due:
                time.sleep(due - time.monotonic())
            n += 1
            q.cmd('screendump', filename=os.path.join(os.path.abspath(out), 'f-%04d.ppm' % n))
            times.write('%.3f\n' % (time.monotonic() - t0))
    print(n, 'frames')


if __name__ == '__main__':
    main()
