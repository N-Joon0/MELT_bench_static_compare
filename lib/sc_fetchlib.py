"""Download and checksum helpers (runs inside the target container; copied from MELT_bench/scripts/fetch_target.py, commit 8d37e4f, trimmed).
The cache directory is /cache (a host directory, mounted by sc.py). archive.apache.org serves about 10 KB/s per connection from the Seoul server:
files over 4 MB are fetched in parallel byte ranges (falls back to one stream)."""
import concurrent.futures as cf
import hashlib
import os
import shutil
import urllib.request

CACHE = os.environ.get("SC_CACHE", "/cache")


def digest(path, alg):
    h = hashlib.new(alg)
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def download(url, path, parts=16):
    req = urllib.request.Request(url, method="HEAD")
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            size = int(r.headers["Content-Length"])
            ranged = r.headers.get("Accept-Ranges", "").lower() == "bytes"
    except Exception:
        size, ranged = 0, False
    if not ranged or size < 4 << 20:
        urllib.request.urlretrieve(url, path + ".part")
        os.replace(path + ".part", path)
        return
    step = -(-size // parts)
    ranges = [(i * step, min(size, (i + 1) * step) - 1) for i in range(parts)]

    def one(i):
        lo, hi = ranges[i]
        for _ in range(5):
            try:
                rq = urllib.request.Request(url, headers={"Range": f"bytes={lo}-{hi}"})
                with urllib.request.urlopen(rq, timeout=120) as r, open(f"{path}.part{i}", "wb") as f:
                    shutil.copyfileobj(r, f)
                if os.path.getsize(f"{path}.part{i}") == hi - lo + 1:
                    return
            except Exception:
                pass
        raise SystemExit(f"range {i} of {url} failed")

    with cf.ThreadPoolExecutor(parts) as ex:
        list(ex.map(one, range(parts)))
    with open(path + ".part", "wb") as out:
        for i in range(parts):
            with open(f"{path}.part{i}", "rb") as f:
                shutil.copyfileobj(f, out)
            os.remove(f"{path}.part{i}")
    os.replace(path + ".part", path)
