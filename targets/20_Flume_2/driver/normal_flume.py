#!/usr/bin/env python3
"""20_Flume_2 normal triggers (S8 search 2026-12-15), runs inside the target container:
  python3 /scenario/driver/normal_flume.py <kind> <session> <unique>
The node has one logical node per session (nrm<session>, spawned on first use under a lock; the node agent1 with the tail source of the leak trigger is never touched). One trigger writes
one line with <unique> into the session's input file, pushes the config  text(input) -> <sink>  for that logical node through the master's HTTP command page (mastersubmit.jsp), and waits
until the node has pushed the line through to the sink file. A new config closes the previous source and sink of that logical node (the source opens the input file, reads it to EOF and
closes it again). The tail source is not used: TailSource.close() never closes its RandomAccessFile (the leak path).
Kinds: text_text (text sink), text_dfs (dfs sink, Hadoop local file system), text_seq (seqfile sink). Exit 0 = the sink file holds the line."""
import fcntl
import os
import sys
import time
import urllib.parse
import urllib.request

M = "http://127.0.0.1:35871/mastersubmit.jsp"
ROOT = "/work/out/nrm"


def cmd(c, args):
    data = urllib.parse.urlencode({"cmd": c, "args": args}).encode()
    urllib.request.urlopen(urllib.request.Request(M, data=data), timeout=20).read()


def main():
    kind, sess, uniq = sys.argv[1], sys.argv[2], sys.argv[3]
    node = f"nrm{sess}"
    os.makedirs(f"{ROOT}/in", exist_ok=True)
    os.makedirs(f"{ROOT}/run", exist_ok=True)
    inp = f"{ROOT}/in/{node}.txt"
    flag = f"{ROOT}/run/{node}.spawned"
    with open(f"{ROOT}/run/{node}.lock", "a+") as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)
        if not os.path.exists(flag):
            cmd("spawn", f"agent1 {node}")
            open(flag, "w").write("1")
    tok = f"nrmtok{uniq}"
    with open(inp, "w") as f:
        f.write(f"{tok} line for {node}\n")
    if kind == "text_text":
        out = f"{ROOT}/{node}_text.out"
        sink = f'text("{out}")'
    elif kind == "text_dfs":
        out = f"{ROOT}/{node}_dfs.out"
        sink = f'dfs("file://{out}")'
    elif kind == "text_seq":
        out = f"{ROOT}/{node}_seq.out"
        sink = f'seqfile("{out}")'
    else:
        raise SystemExit("unknown kind " + kind)
    if os.path.exists(out):
        os.remove(out)
    cmd("config", f'{node} text("{inp}") {sink}')
    t0 = time.time()
    while time.time() - t0 < 25:
        try:
            if tok.encode() in open(out, "rb").read():
                return
        except OSError:
            pass
        time.sleep(0.2)
    raise SystemExit(f"{kind}: token {tok} not in {out} after 25 s")


if __name__ == "__main__":
    main()
