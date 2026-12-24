#!/usr/bin/env python3
# One STOMP persistent SEND of a 240000-byte message to queue r1401 with a receipt request. Exit 0 when the broker answers with RECEIPT or ERROR (both are normal: after prepare.sh limits the
# file size of the broker, every send fails with ERROR "File too large" and leaves the RandomAccessFile of the next journal file open). Usage: send.py <tag>
import socket, sys
tag = sys.argv[1] if len(sys.argv) > 1 else "x"
s = socket.create_connection(("127.0.0.1", 61613), timeout=30)
def rd():
    buf = b""
    while b"\0" not in buf:
        d = s.recv(65536)
        if not d:
            break
        buf += d
    return buf
s.sendall(b"CONNECT\nlogin:u\npasscode:p\n\n\0")
r = rd()
if not r.startswith(b"CONNECTED"):
    sys.exit("no CONNECTED: %r" % r[:80])
body = b"x" * 240000
s.sendall(b"SEND\ndestination:/queue/r1401\npersistent:true\nreceipt:r-" + tag.encode() + b"\ncontent-length:240000\n\n" + body + b"\0")
r = rd()
s.close()
if r.startswith(b"RECEIPT") or r.startswith(b"ERROR"):
    print(r.split(b"\n")[0].decode(), r[:200].decode(errors="replace").replace("\n", " | ") if r.startswith(b"ERROR") else "")
    sys.exit(0)
sys.exit("unexpected reply: %r" % r[:120])
