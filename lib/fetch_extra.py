#!/usr/bin/env python3
"""Downloads one extra archive (a second system of a target, named in its fetch.sh) into the shared cache, checks its checksum and prints the cached path.

  python3 -I lib/fetch_extra.py <url> <sha256|sha512|sha1> <hex digest>

Same cache (/cache) and parallel range download as lib/sc_fetchlib.py. Nothing is deleted; a cached file with a wrong digest stops the script.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sc_fetchlib as ft  # noqa: E402


def main():
    url, alg, want = sys.argv[1], sys.argv[2], sys.argv[3].lower()
    os.makedirs(ft.CACHE, exist_ok=True)
    path = f"{ft.CACHE}/extra__{os.path.basename(url)}"
    if not os.path.exists(path):
        print(f"download {url}", file=sys.stderr, flush=True)
        ft.download(url, path)
    got = ft.digest(path, alg)
    if got != want:
        raise SystemExit(f"{alg} mismatch for {url}: want {want} got {got} (file {path} kept)")
    print(path)


if __name__ == "__main__":
    main()
