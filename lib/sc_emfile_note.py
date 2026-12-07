#!/usr/bin/env python3
"""Read the EMFILE note files written by the patched JDK (EMFILE_NOTE_FILE=<base> -> <base>.<pid>, see MELT_bench tools/jdk-emfile/patches).
Usage: python3 sc_emfile_note.py <base-or-file> [--json]      (run with -I is fine)
Header: magic, pid, max, total, first_ns, last_ns; then max records (ts_ns, tid). The patch records every EMFILE seen in getErrorString (MELT_bench tools/jdk-emfile/patches)."""
import glob
import json
import mmap
import os
import struct
import sys

HDR = struct.Struct("<QQQQqq")
REC = struct.Struct("<qq")
MAGIC = 0x454d46494c454e32


def read(path):
    with open(path, "rb") as f:
        m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
    magic, pid, mx, total, first, last = HDR.unpack_from(m, 0)
    if magic != MAGIC:
        return None
    recs = []
    for i in range(min(total, mx)):
        ts, tid = REC.unpack_from(m, HDR.size + i * REC.size)
        if ts:
            recs.append({"ts_ns": ts, "tid": tid})
    return {"file": path, "pid": pid, "total": total, "first_ns": first, "last_ns": last, "records": recs}


if __name__ == "__main__":
    base = sys.argv[1]
    files = [base] if os.path.isfile(base) else sorted(glob.glob(base + ".*"))
    out = [r for r in (read(p) for p in files) if r]
    if "--json" in sys.argv:
        print(json.dumps(out))
    else:
        for r in out:
            print(f"{r['file']}: pid={r['pid']} total={r['total']} first={r['first_ns']/1e9:.3f} last={r['last_ns']/1e9:.3f} stored={len(r['records'])}")
