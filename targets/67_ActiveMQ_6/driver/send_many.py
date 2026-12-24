#!/usr/bin/env python3
# One STOMP connection, k persistent SENDs of a small body to queue r1401, each with a receipt request (the trigger since 2026-12-23; send.py is used only by prepare.sh).
# After prepare.sh filled journal file data-1 to within about 1.5 KB of maxFileLength (600000) and limited the broker's file size (RLIMIT_FSIZE 500000),
# every send that does not fit retries the rotation to data-2 (AsyncDataManager.allocateLocation), setLength(524288) throws "File too large" and the
# RandomAccessFile of data-2 stays open (DataFile.openRandomAccessFile, AMQ-2478): one leaked fd per send. Usage: send_many.py <tag> [k] [size]
import socket, sys
tag = sys.argv[1] if len(sys.argv) > 1 else "x"
k = int(sys.argv[2]) if len(sys.argv) > 2 else 50
size = int(sys.argv[3]) if len(sys.argv) > 3 else 2000
s = socket.create_connection(("127.0.0.1", 61613), timeout=30)
buf = b""
def rd():
    global buf
    while b"\0" not in buf:
        d = s.recv(65536)
        if not d:
            break
        buf += d
    i = buf.find(b"\0")
    if i < 0:
        f, buf = buf, b""
        return f
    f, buf = buf[:i], buf[i + 1:]
    return f.lstrip(b"\n")
s.sendall(b"CONNECT\nlogin:u\npasscode:p\n\n\0")
if not rd().startswith(b"CONNECTED"):
    sys.exit("no CONNECTED")
body = b"y" * size
nerr = nrec = 0
for j in range(k):
    s.sendall(b"SEND\ndestination:/queue/r1401\npersistent:true\nreceipt:r-%s-%d\ncontent-length:%d\n\n" % (tag.encode(), j, size) + body + b"\0")
    r = rd()
    if r.startswith(b"ERROR"):
        nerr += 1
    elif r.startswith(b"RECEIPT"):
        nrec += 1
    else:
        sys.exit("unexpected reply after %d sends: %r" % (j, r[:120]))
s.close()
print("sent %d errors %d receipts %d" % (k, nerr, nrec))
sys.exit(0)
