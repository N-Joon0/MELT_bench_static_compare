#!/usr/bin/env python3
"""Compile source files of the target and swap the classes into the shipped jars of the run tree (/work/<dist>). Runs inside the target container (sc.py build).

  sc_build.py --variant rebuilt                     recompile the unmodified leak files of recipe.json from /src (the rebuild control: same code, our compiler)
  sc_build.py --variant patched --patched-dir DIR   compile the .java files of DIR that differ from /src (or are new) and swap them in

DIR has the layout of the source root (`sc.py src-path <target>` prints the host path of it): the file <DIR>/<relative path of a source file> replaces <src root>/<same path>.
A single top-level directory in DIR with the name of the source root is accepted too. Only files that differ from the pristine source are compiled.

How it works (no Maven, no Ant, no dependency download):
  1. javac -proc:none --release R -cp <every jar under /work/<dist dir>> -d <out> <changed files>
     R = class-file version of the original class in the shipped jar (Java 18 -> 18, below 8 -> 8).
  2. every produced class replaces the same entry in every jar of the run tree that has it (all other entries are copied unchanged in their order);
     nested classes of the compiled source files that the new build no longer produces are removed; classes with no old entry go into the jar of the first old class.
  3. signature files of a changed jar are dropped.
The result is written to /logs/build/<variant>.json (files, release, jars changed, classes replaced, compile time).
Exit codes: 0 swapped, 2 compile error (patch rejected by the compiler), 3 nothing to compile / setup error.
"""
import argparse
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile


def die(code, msg):
    print(msg, file=sys.stderr, flush=True)
    sys.exit(code)


def read(path):
    with open(path, "rb") as f:
        return f.read()


def package_and_class(path):
    text = read(path).decode("utf-8", "replace")
    m = re.search(r"^\s*package\s+([\w.]+)\s*;", text, re.M)
    return (m.group(1) if m else ""), os.path.splitext(os.path.basename(path))[0]


def choose_files(rec, src_root, variant, patched_dir):
    """[(abs path, rel path)] of the .java files to compile."""
    if variant == "rebuilt":
        return [(f"{src_root}/{r}", r) for r in rec["leak_files"]]
    base = patched_dir
    tops = [e for e in os.listdir(base) if not e.startswith(".")]
    if len(tops) == 1 and os.path.isdir(f"{base}/{tops[0]}") and tops[0] == os.path.basename(src_root.rstrip("/")):
        base = f"{base}/{tops[0]}"
    out = []
    for dirpath, _, names in os.walk(base):
        for n in names:
            if not n.endswith(".java"):
                continue
            p = f"{dirpath}/{n}"
            rel = os.path.relpath(p, base)
            orig = f"{src_root}/{rel}"
            if not os.path.exists(orig) or read(orig) != read(p):
                out.append((p, rel))
    return sorted(out, key=lambda x: x[1])


def all_jars(root):
    jars = []
    for dirpath, _, names in os.walk(root):
        for n in names:
            if n.endswith(".jar"):
                jars.append(f"{dirpath}/{n}")
    return sorted(jars)


def index_jars(jars):
    """{entry name: [jar, ...]} for .class entries."""
    idx = {}
    for j in jars:
        try:
            with zipfile.ZipFile(j) as z:
                for n in z.namelist():
                    if n.endswith(".class"):
                        idx.setdefault(n, []).append(j)
        except zipfile.BadZipFile:
            pass
    return idx


def class_major(jar, entry):
    with zipfile.ZipFile(jar) as z:
        b = z.read(entry)
    return int.from_bytes(b[6:8], "big")


def rewrite_jar(jar, replace, remove):
    """Rewrites jar: entries in `replace` {name: bytes} replaced in place, entries in `remove` dropped, new names in `replace` appended; signature files dropped."""
    fd, tmp = tempfile.mkstemp(suffix=".jar", dir=os.path.dirname(jar))
    os.close(fd)
    done = set()
    sig = 0
    with zipfile.ZipFile(jar) as zin, zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as zout:
        for info in zin.infolist():
            n = info.filename
            if re.match(r"META-INF/[^/]+\.(SF|RSA|DSA|EC)$", n):
                sig += 1
                continue
            if n in remove:
                continue
            if n in replace:
                zi = zipfile.ZipInfo(n, date_time=info.date_time)
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.external_attr = info.external_attr
                zout.writestr(zi, replace[n])
                done.add(n)
            else:
                zout.writestr(info, zin.read(n))
        for n, data in replace.items():
            if n not in done:
                zi = zipfile.ZipInfo(n, date_time=time.localtime()[:6])
                zi.compress_type = zipfile.ZIP_DEFLATED
                zout.writestr(zi, data)
    mode = os.stat(jar).st_mode
    os.replace(tmp, jar)
    os.chmod(jar, mode)
    return sig


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--variant", required=True, choices=["rebuilt", "patched"])
    ap.add_argument("--patched-dir")
    ap.add_argument("--extra-libs-dir", help="jars appended to the END of the compile classpath only (compile-time dependencies the shipped distribution lacks); they are never swapped into")
    a = ap.parse_args()
    t_all = time.time()
    rec = json.load(open("/scenario/recipe.json"))
    info = json.load(open("/src/.sc_src.json"))
    src_root = info["root"]
    dist_root = f"/work/{rec['dist']['dir']}"
    if not os.path.isdir(dist_root):
        die(3, f"{dist_root} missing: run `sc.py reset` first")
    if a.variant == "patched" and not (a.patched_dir and os.path.isdir(a.patched_dir)):
        die(3, "--patched-dir DIR is required for the patched variant")
    files = choose_files(rec, src_root, a.variant, a.patched_dir)
    if not files:
        die(3, "no .java file differs from the pristine source: nothing to compile")
    for p, rel in files:
        if not os.path.exists(p):
            die(3, f"source file missing: {p}")
    jars = all_jars(dist_root)
    idx = index_jars(jars)
    # release: class-file version of the original class of the first file
    pkg, cls = package_and_class(files[0][0])
    first_entry = (pkg.replace(".", "/") + "/" if pkg else "") + cls + ".class"
    holders = idx.get(first_entry, [])
    major = class_major(holders[0], first_entry) if holders else 52
    release = max(major - 44, 8)
    jdk_ver = int(os.environ.get("JDK_VERSION", "11"))
    release = min(release, jdk_ver)
    out = tempfile.mkdtemp(prefix="sc_build_", dir="/tmp")
    javac = f"{os.environ.get('JDK_HOME', '/usr/lib/jvm/java-11-openjdk-amd64')}/bin/javac"
    cmd = [javac, "-nowarn", "-proc:none", "-encoding", "UTF-8", "--release", str(release), "-cp", ":".join(jars + (all_jars(a.extra_libs_dir) if a.extra_libs_dir and os.path.isdir(a.extra_libs_dir) else [])), "-d", out] + [p for p, _ in files]
    t0 = time.time()
    r = subprocess.run(cmd, capture_output=True, text=True)
    skipped_libs = []
    while r.returncode != 0 and a.extra_libs_dir and len(skipped_libs) < 50:
        # an extra compile-time jar that this javac cannot read (for example "Invalid CEN header") is dropped from the classpath and the compile is repeated; never a jar of the distribution
        m = re.search(r"error reading (%s/\S+\.jar)" % re.escape(a.extra_libs_dir.rstrip("/")), r.stdout + r.stderr)
        if not m or m.group(1) not in cmd[cmd.index("-cp") + 1].split(":"):
            break
        skipped_libs.append(os.path.basename(m.group(1)))
        cp = [x for x in cmd[cmd.index("-cp") + 1].split(":") if x != m.group(1)]
        cmd[cmd.index("-cp") + 1] = ":".join(cp)
        r = subprocess.run(cmd, capture_output=True, text=True)
    compile_s = time.time() - t0
    os.makedirs("/logs/build", exist_ok=True)
    res = {"variant": a.variant, "extra_libs_skipped_unreadable": skipped_libs, "extra_libs": len(all_jars(a.extra_libs_dir)) if a.extra_libs_dir and os.path.isdir(a.extra_libs_dir) else 0, "files": [rel for _, rel in files], "release": release, "original_class_major": major, "compile_s": round(compile_s, 2),
           "javac_exit": r.returncode, "javac_output_tail": (r.stdout + r.stderr)[-3000:]}
    if r.returncode != 0:
        res["status"] = "compile_error"
        json.dump(res, open(f"/logs/build/{a.variant}.json", "w"), indent=1)
        print((r.stdout + r.stderr)[-3000:], file=sys.stderr)
        sys.exit(2)
    produced = {}
    for dirpath, _, names in os.walk(out):
        for n in names:
            if n.endswith(".class"):
                p = f"{dirpath}/{n}"
                produced[os.path.relpath(p, out)] = read(p)
    # outer classes of the compiled files -> nested entries of the old build that must go when the new build no longer has them
    outer = set()
    for name in produced:
        outer.add(re.sub(r"\$.*$", "", name[:-6]))
    per_jar = {}
    for name, data in produced.items():
        for j in idx.get(name, []):
            per_jar.setdefault(j, {"replace": {}, "remove": set()})["replace"][name] = data
    for entry, js in idx.items():
        base = entry[:-6]
        if "$" in base and re.sub(r"\$.*$", "", base) in outer and entry not in produced:
            for j in js:
                per_jar.setdefault(j, {"replace": {}, "remove": set()})["remove"].add(entry)
    new_only = [n for n in produced if n not in idx]
    if new_only:
        home = holders[0] if holders else (jars[0] if jars else None)
        if home is None:
            die(3, "no jar to hold the new classes")
        for n in new_only:
            per_jar.setdefault(home, {"replace": {}, "remove": set()})["replace"][n] = produced[n]
    if not per_jar:
        die(3, "no jar of the run tree contains the compiled classes: wrong source tree or wrong target?")
    changed, sigs = [], 0
    for j, d in sorted(per_jar.items()):
        sigs += rewrite_jar(j, d["replace"], d["remove"])
        changed.append({"jar": os.path.relpath(j, "/work"), "replaced": len(d["replace"]), "removed": len(d["remove"])})
    shutil.rmtree(out, ignore_errors=True)
    res.update({"status": "swapped", "classes_produced": len(produced), "new_classes": len(new_only), "jars_changed": changed, "signature_files_dropped": sigs,
                "total_s": round(time.time() - t_all, 2)})
    json.dump(res, open(f"/logs/build/{a.variant}.json", "w"), indent=1)
    print(json.dumps({k: res[k] for k in ("variant", "files", "release", "compile_s", "classes_produced", "jars_changed", "status")}, indent=1), flush=True)


if __name__ == "__main__":
    main()
