"""Admin statements of 23_StarRocks over the MySQL protocol (own minimal client, python standard library only; the image has no mysql client and nothing is
installed into it). Logs in as root (StarRocks ships root without a password, mysql_native_password, empty auth response) and runs each statement given on
the command line; prints OK / the result rows / the error text. Exit 0 only when every statement succeeded. Used by prepare.sh inside the container.

  python3 -I sr_admin.py [--host 127.0.0.1] [--port 9030] [--wait 180] "<statement>" ...
"""
import argparse
import socket
import struct
import sys
import time


class My:
    def __init__(self, host, port, user="root", timeout=30):
        self.s = socket.create_connection((host, port), timeout=timeout)
        seq, hs = self.rd()
        if hs[0] == 0xff:
            raise RuntimeError("handshake error " + hs[3:].decode(errors="replace"))
        caps = 0x1 | 0x4 | 0x200 | 0x8000 | 0x80000           # LONG_PASSWORD, LONG_FLAG, PROTOCOL_41, SECURE_CONNECTION, PLUGIN_AUTH
        body = struct.pack('<IIB', caps, 1 << 24, 33) + b'\0' * 23 + user.encode() + b'\0' + b'\x00' + b'mysql_native_password\0'
        self.wr(body, seq + 1)
        _, r = self.rd()
        if r[0] == 0xfe:                                     # auth switch: answer with the empty password
            self.wr(b'', 3)
            _, r = self.rd()
        if r[0] != 0x00:
            raise RuntimeError("login failed: " + r[3:].decode(errors="replace"))

    def rd(self):
        h = b''
        while len(h) < 4:
            d = self.s.recv(4 - len(h))
            if not d:
                raise EOFError("connection closed")
            h += d
        n = h[0] | h[1] << 8 | h[2] << 16
        p = b''
        while len(p) < n:
            d = self.s.recv(n - len(p))
            if not d:
                raise EOFError("connection closed")
            p += d
        return h[3], p

    def wr(self, body, seq):
        self.s.sendall(struct.pack('<I', len(body))[:3] + bytes([seq & 0xff]) + body)

    @staticmethod
    def lenenc(p, i):
        c = p[i]
        if c < 0xfb:
            return c, i + 1
        if c == 0xfb:
            return None, i + 1
        if c == 0xfc:
            return struct.unpack('<H', p[i + 1:i + 3])[0], i + 3
        if c == 0xfd:
            return int.from_bytes(p[i + 1:i + 4], 'little'), i + 4
        return struct.unpack('<Q', p[i + 1:i + 9])[0], i + 9

    def query(self, sql):
        """Returns ("ok", None), ("rows", [[...], ...]) or raises RuntimeError with the server's error text."""
        self.wr(b'\x03' + sql.encode(), 0)
        _, p = self.rd()
        if p[0] == 0x00:
            return "ok", None
        if p[0] == 0xff:
            raise RuntimeError(p[9:].decode(errors="replace") if p[3:4] == b'#' else p[3:].decode(errors="replace"))
        ncol, _ = self.lenenc(p, 0)
        for _ in range(ncol):
            self.rd()
        _, p = self.rd()                                     # EOF after the column definitions
        rows = []
        while True:
            _, p = self.rd()
            if p[0] == 0xfe and len(p) < 9:
                return "rows", rows
            if p[0] == 0xff:
                raise RuntimeError(p[3:].decode(errors="replace"))
            i, row = 0, []
            while i < len(p):
                n, i = self.lenenc(p, i)
                if n is None:
                    row.append(None)
                else:
                    row.append(p[i:i + n].decode(errors="replace"))
                    i += n
            rows.append(row)

    def close(self):
        try:
            self.wr(b'\x01', 0)
        except OSError:
            pass
        self.s.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=9030)
    ap.add_argument("--wait", type=float, default=180, help="seconds to retry the login while the FE is still starting")
    ap.add_argument("sql", nargs="+")
    a = ap.parse_args()
    t0 = time.time()
    while True:
        try:
            m = My(a.host, a.port)
            break
        except (OSError, EOFError, RuntimeError) as e:
            if time.time() - t0 > a.wait:
                print("LOGIN FAILED", type(e).__name__, e, flush=True)
                return 1
            time.sleep(2)
    rc = 0
    for sql in a.sql:
        try:
            kind, rows = m.query(sql)
            print(f"OK  {sql[:120]}" if kind == "ok" else f"ROWS {sql[:120]}\n" + "\n".join("    " + " | ".join(str(c) for c in r) for r in rows), flush=True)
        except RuntimeError as e:
            print(f"ERR {sql[:120]}: {e}", flush=True)
            rc = 1
    m.close()
    return rc


if __name__ == "__main__":
    sys.exit(main())
