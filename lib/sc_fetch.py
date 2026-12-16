#!/usr/bin/env python3
"""Fetch one target inside its container: the shipped server distribution (the bug version, checksum pinned in recipe.json) into /pristine,
the matching source tree into /src, then the target's own fetch.sh (extra jars, config files). Run by `sc.py fetch <target>`.

Mounts: /scenario (targets/<t>, ro), /cache (downloads), /pristine (extracted distribution, never run), /src (source tree), /sc (this lib directory, ro).
Nothing is deleted or overwritten: an existing extracted tree is kept.
Source checksums: apache.org source archives publish a checksum file next to them (<url>.sha512 / .sha256), which is checked. A source archive without a published checksum
(GitHub tag tarballs) is pinned on first download: its sha256 goes into /src/.sc_src.json and is compared on every later fetch.
"""
import json
import os
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sc_fetchlib as ft  # noqa: E402


def sh(cmd, **kw):
    r = subprocess.run(cmd, **kw)
    if r.returncode:
        raise SystemExit(f"command failed ({r.returncode}): {' '.join(cmd)}")


def extract(archive, dest):
    os.makedirs(dest, exist_ok=True)
    if archive.endswith(".zip"):
        sh(["unzip", "-q", "-o", archive, "-d", dest])
    else:
        sh(["tar", "-xf", archive, "-C", dest])


def top_dirs(dest):
    return sorted(e for e in os.listdir(dest) if not e.startswith("."))


def published_checksum(url, alg):
    """The hex digest in <url>.<alg>: either one word of 40/64/128 hex chars, or the digest in groups ("name.tar.gz: AB12 CD34 ..."); None when there is no such file."""
    import urllib.request
    try:
        with urllib.request.urlopen(url + "." + alg, timeout=60) as r:
            text = r.read().decode("utf-8", "replace")
    except Exception:
        return None
    import re
    m = re.search(r"(?<![0-9a-fA-F])([0-9a-fA-F]{128}|[0-9a-fA-F]{64}|[0-9a-fA-F]{40})(?![0-9a-fA-F])", text)
    if m:
        return m.group(1).lower()
    body = text.split(":", 1)[1] if ":" in text else text
    compact = "".join(ch for ch in body if ch in "0123456789abcdefABCDEF")
    return compact.lower() if len(compact) in (40, 64, 128) else None


def main():
    rec = json.load(open("/scenario/recipe.json"))
    name = rec["name"]
    os.makedirs(ft.CACHE, exist_ok=True)
    # 1. distribution
    d = rec["dist"]
    fname = os.path.basename(d["url"])
    path = f"{ft.CACHE}/{name}__{fname}"
    if not os.path.exists(path):
        print(f"download {d['url']}", flush=True)
        ft.download(d["url"], path)
    if d.get("alg"):
        got = ft.digest(path, d["alg"])
        if got != d["sha"]:
            raise SystemExit(f"{d['alg']} mismatch for {fname}: want {d['sha']} got {got}")
        print(f"dist {d['alg']} ok {got[:16]}...", flush=True)
    else:
        print(f"WARNING: no checksum pinned for {fname}; sha256 {ft.digest(path, 'sha256')}", flush=True)
    if not os.path.exists(f"/pristine/{d['dir']}"):                # dist.dir = top-level entry of the distribution: a directory, or the file itself (war/jar distributions, or a tarball without one top directory)
        if fname.endswith((".war", ".jar")):
            print(f"copy {fname} into /pristine", flush=True)
            os.makedirs("/pristine", exist_ok=True)
            shutil.copy(path, f"/pristine/{fname}")                # the cache name carries the target prefix, the server needs the shipped file name
        else:
            print(f"extract {fname} into /pristine", flush=True)
            extract(path, "/pristine")
    # 2. source tree
    s = rec["source"]
    lock = "/src/.sc_src.json"
    if s.get("in_dist"):
        root = f"/src/{d['dir']}"
        if not os.path.isdir(f"{root}/{s['in_dist']}"):
            os.makedirs(root, exist_ok=True)
            sh(["cp", "-a", f"/pristine/{d['dir']}/{s['in_dist']}", f"{root}/"] if s["in_dist"].count("/") == 0 else
               ["bash", "-c", f"mkdir -p {root}/$(dirname {s['in_dist']}) && cp -a /pristine/{d['dir']}/{s['in_dist']} {root}/$(dirname {s['in_dist']})/"])
        json.dump({"root": root, "from": "distribution (src/ of the shipped tarball)"}, open(lock, "w"), indent=1)
    else:
        sname = f"{name}__src__{os.path.basename(s['url'])}"
        spath = f"{ft.CACHE}/{sname}"
        if not os.path.exists(spath):
            print(f"download {s['url']}", flush=True)
            ft.download(s["url"], spath)
        info = json.load(open(lock)) if os.path.exists(lock) else {}
        if s.get("checksum_alg"):
            want = published_checksum(s["url"], s["checksum_alg"])
            got = ft.digest(spath, s["checksum_alg"])
            if want is None:
                print(f"WARNING: no published {s['checksum_alg']} for {s['url']}; computed {got}", flush=True)
            elif want != got:
                raise SystemExit(f"source {s['checksum_alg']} mismatch: published {want} computed {got} ({spath} kept)")
            else:
                print(f"source {s['checksum_alg']} ok (published) {got[:16]}...", flush=True)
        sha256 = ft.digest(spath, "sha256")
        if info.get("sha256") and info["sha256"] != sha256:
            raise SystemExit(f"source sha256 changed since the first fetch: {info['sha256']} -> {sha256}")
        if not info.get("root") or not os.path.isdir(info["root"]):
            os.makedirs("/src", exist_ok=True)
            before = set(top_dirs("/src"))
            print(f"extract {sname} into /src", flush=True)
            extract(spath, "/src")
            new = [e for e in top_dirs("/src") if e not in before]
            info["root"] = f"/src/{new[0]}" if len(new) == 1 else "/src"
        info.update({"url": s["url"], "sha256": sha256})
        json.dump(info, open(lock, "w"), indent=1)
        print(f"source root {info['root']}", flush=True)
    # 3. the target's own fetch steps
    if os.path.exists("/scenario/fetch.sh"):
        print("run fetch.sh", flush=True)
        env = dict(os.environ, JAVA_HOME=os.environ.get("JDK_HOME", "/usr/lib/jvm/java-11-openjdk-amd64"))
        sh(["bash", "/scenario/fetch.sh"], env=env)
    open("/pristine/.sc_fetch_done", "w").write("ok\n")
    print("fetch done", flush=True)


if __name__ == "__main__":
    main()
