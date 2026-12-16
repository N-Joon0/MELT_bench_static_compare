#!/usr/bin/env python3
"""10_Zeppelin normal triggers (S8 search 2026-12-15), runs inside the target container: python3 /scenario/driver/normal_zep.py <kind> [unique]
Every kind is a short REST sequence against the Zeppelin server (http://127.0.0.1:8080/api) that touches files / sockets and releases them again; none of them launches the Spark
interpreter (the leak path of ZEPPELIN-6256). Shared state (a note with a %md paragraph, one with a %sh paragraph) is created on first use under a file lock in /work/run (boot wipes it).
Exit 0 = success."""
import fcntl
import json
import os
import sys
import time
import urllib.request

B = "http://127.0.0.1:8080/api"
RUN = "/work/run"


def call(method, path, body=None, timeout=60):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(B + path, data=data, method=method, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        txt = r.read().decode()
    try:
        j = json.loads(txt)
    except ValueError:
        return txt
    if isinstance(j, dict) and j.get("status") not in (None, "OK"):
        raise SystemExit(f"{method} {path}: {txt[:200]}")
    return j


def shared(tag, text):
    """note with one paragraph `text`, created on first use under a lock; returns (note id, paragraph id)."""
    os.makedirs(RUN, exist_ok=True)
    f = f"{RUN}/nrm_{tag}.ids"
    with open(f"{RUN}/nrm_{tag}.lock", "a+") as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)
        if os.path.exists(f):
            return open(f).read().split()
        nid = call("POST", "/notebook", {"name": f"nrm_{tag}", "paragraphs": [{"title": "p", "text": text}]})["body"]
        pid = call("GET", f"/notebook/{nid}")["body"]["paragraphs"][0]["id"]
        open(f + ".tmp", "w").write(f"{nid} {pid}")
        os.replace(f + ".tmp", f)
        return [nid, pid]


def run_para(nid, pid, want):
    r = call("POST", f"/notebook/run/{nid}/{pid}", timeout=120)
    b = r["body"]
    out = json.dumps(b.get("msg"))
    if b.get("code") != "SUCCESS" or want not in out:
        raise SystemExit(f"paragraph failed: {json.dumps(b)[:300]}")


def main():
    kind = sys.argv[1]
    u = sys.argv[2] if len(sys.argv) > 2 else str(int(time.time() * 1000))
    if kind == "note_cycle":                      # create a note (writes the .zpln file), delete it again
        nid = call("POST", "/notebook", {"name": f"nrmc_{u}", "paragraphs": [{"text": "%md cycle"}]})["body"]
        call("DELETE", f"/notebook/{nid}")
    elif kind == "note_clone":                    # clone of a shared note (reads + writes note files), delete the clone
        nid, _ = shared("md", "%md hello")
        c = call("POST", f"/notebook/{nid}", {"name": f"nrmcl_{u}"})["body"]
        call("DELETE", f"/notebook/{c}")
    elif kind == "note_export":
        nid, _ = shared("md", "%md hello")
        r = call("GET", f"/notebook/export/{nid}")
        if "paragraphs" not in json.dumps(r):
            raise SystemExit("export has no paragraphs")
    elif kind == "para_update":                   # rewrite the text of a paragraph of the shared note (the note file is saved)
        nid, pid = shared("md", "%md hello")
        call("PUT", f"/notebook/{nid}/paragraph/{pid}", {"title": "p", "text": f"%md hello {u}"})
    elif kind == "md_run":                        # run a %md paragraph (Zeppelin server <-> md interpreter process, thrift sockets)
        nid, pid = shared("md", "%md hello")
        run_para(nid, pid, "markdown-body")
    elif kind == "sh_run":                        # run a %sh paragraph
        nid, pid = shared("sh", "%sh echo nrm_sh_ok")
        run_para(nid, pid, "nrm_sh_ok")
    elif kind == "credential":                    # PUT / DELETE a credential (conf/credentials.json)
        call("PUT", "/credential", {"entity": f"nrm{u}", "username": "u", "password": "p"})
        call("DELETE", f"/credential/nrm{u}")
    elif kind == "note_rename":                   # create a note and rename it (file rename), delete it
        nid = call("POST", "/notebook", {"name": f"nrmr_{u}", "paragraphs": [{"text": "%md r"}]})["body"]
        call("PUT", f"/notebook/{nid}/rename", {"name": f"nrmr2_{u}"})
        call("DELETE", f"/notebook/{nid}")
    elif kind == "note_perm":                     # notebook permissions (conf/notebook-authorization.json), then delete
        nid = call("POST", "/notebook", {"name": f"nrmp_{u}", "paragraphs": [{"text": "%md p"}]})["body"]
        call("PUT", f"/notebook/{nid}/permissions", {"owners": [], "readers": [], "runners": [], "writers": []})
        call("DELETE", f"/notebook/{nid}")
    elif kind == "note_import":                   # import a note from json, delete it
        j = json.dumps({"name": f"nrmi_{u}", "paragraphs": [{"text": "%md imp"}]})
        req = urllib.request.Request(B + "/notebook/import", data=j.encode(), method="POST", headers={"Content-Type": "application/json"})
        r = json.loads(urllib.request.urlopen(req, timeout=60).read().decode())
        if r.get("status") != "OK":
            raise SystemExit(f"import failed: {r}")
        call("DELETE", f"/notebook/{r['body']}")
    else:
        raise SystemExit("unknown kind " + kind)


if __name__ == "__main__":
    main()
