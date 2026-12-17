#!/usr/bin/env python3
"""Small QMP client for the Cocon VM tests.

Usage:
  qmp.py SOCKET screendump FILE.png
  qmp.py SOCKET type TEXT          (\\n in TEXT presses Enter)
  qmp.py SOCKET key KEY[+KEY...]   (QEMU qcodes, e.g. ctrl+alt+f3, ret)
  qmp.py SOCKET quit
  qmp.py SOCKET snapshot DEVICE FILE.qcow2   (external snapshot)
"""
import json
import socket
import sys
import time

SHIFTED = {
    '!': '1', '@': '2', '#': '3', '$': '4', '%': '5', '^': '6', '&': '7',
    '*': '8', '(': '9', ')': '0', '_': 'minus', '+': 'equal', ':': 'semicolon',
    '"': 'apostrophe', '<': 'comma', '>': 'dot', '?': 'slash', '~': 'grave_accent',
}
PLAIN = {
    '-': 'minus', '=': 'equal', '.': 'dot', ',': 'comma', '/': 'slash',
    ';': 'semicolon', "'": 'apostrophe', ' ': 'spc', '\n': 'ret', '\t': 'tab',
}


class QMP:
    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(path)
        self.buf = b''
        self._read()                      # greeting
        self.cmd('qmp_capabilities')

    def _read(self):
        while b'\n' not in self.buf:
            data = self.sock.recv(65536)
            if not data:
                raise SystemExit('qmp: connection closed')
            self.buf += data
        line, self.buf = self.buf.split(b'\n', 1)
        return json.loads(line)

    def cmd(self, name, **args):
        msg = {'execute': name}
        if args:
            msg['arguments'] = args
        self.sock.sendall(json.dumps(msg).encode() + b'\n')
        while True:
            r = self._read()
            if 'return' in r:
                return r['return']
            if 'error' in r:
                raise SystemExit('qmp: %s: %s' % (name, r['error'].get('desc')))
            # asynchronous events are skipped

    def keys(self, codes):
        self.cmd('send-key', keys=[{'type': 'qcode', 'data': c} for c in codes])
        time.sleep(0.08)


def char_codes(ch):
    if ch.isalpha() and ch.isascii():
        return ['shift', ch.lower()] if ch.isupper() else [ch]
    if ch.isdigit():
        return [ch]
    if ch in PLAIN:
        return [PLAIN[ch]]
    if ch in SHIFTED:
        return ['shift', SHIFTED[ch]]
    raise SystemExit('qmp: no key for %r' % ch)


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    q = QMP(sys.argv[1])
    op = sys.argv[2]
    if op == 'screendump':
        q.cmd('screendump', filename=sys.argv[3], format='png')
    elif op == 'type':
        text = sys.argv[3].encode().decode('unicode_escape')
        for ch in text:
            q.keys(char_codes(ch))
    elif op == 'key':
        q.keys(sys.argv[3].split('+'))
    elif op == 'cmd':
        q.cmd(sys.argv[3])
    elif op == 'quit':
        q.cmd('quit')
    elif op == 'snapshot':
        # snapshot DEVICE FILE: new writes go to FILE (a qcow2 overlay),
        # the current disk file stays as it is now (read-only backing)
        q.cmd('blockdev-snapshot-sync', device=sys.argv[3],
              **{'snapshot-file': sys.argv[4], 'format': 'qcow2'})
    else:
        raise SystemExit(__doc__)


if __name__ == '__main__':
    main()
