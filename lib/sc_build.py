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
  Distributions that are not a directory of jars (recipe.json, added for these):
    - dist.dir is a single .war / .jar file (run with `java -jar`): the archive is unpacked to a temporary tree, the swap is done in that tree (nested jars in WEB-INF/lib or BOOT-INF/lib,
      loose classes in WEB-INF/classes or BOOT-INF/classes) and the archive is written again with the same entry order and the same compression of every entry (Spring Boot nested jars stay STORED).
    - "swap_dirs": [relative dirs under /work] (an exploded war that the server runs, for example <tomcat>/webapps/<app>): those directories are used instead of dist.dir.
    - loose classes under .../WEB-INF/classes and .../BOOT-INF/classes of the tree are handled like a jar (compile classpath, replacement, new classes).
    - .nar files of the tree (NiFi): unpacked, their jars are on the classpath and swapped into, a changed .nar is written again (same entry order and compression).
      Classpath order as NiFi's class loaders resolve (nifi_order): jars outside the nars, then the chain jetty nar -> dependency nars -> the nar of each compiled class, then the other nars.
    - "nested_wars": [paths under /work of .war files inside the tree that the server deploys]: unpacked, their WEB-INF/lib jars and WEB-INF/classes are swapped into and
      placed after the tree's jars on the classpath, a changed war is written again (same entry order and compression). Opt-in, only targets that list it (14_Solr).
    - "flat_jar": true (dist.dir is a single shaded jar with its classes at the top level, no BOOT-INF/WEB-INF): the root of the unpacked jar is handled like a loose
      classes directory, the jar is written again as above. Opt-in, only targets that set it (34_SirixDB).
  "evaluate_sourcepath": [dirs relative to the source root]: passed to javac as -sourcepath (with -implicit:none) for types the shipped jars lack (constants-only interfaces).
  A compiled file of the pristine source whose class no jar of the run tree holds stops the build (exit 3, status class_not_in_dist) instead of adding an unused copy.
The result is written to /logs/build/<variant>.json (files, release, jars changed, classes replaced, compile time).
Exit codes: 0 swapped, 2 compile error (patch rejected by the compiler), 3 nothing to compile / setup error.
"""
import argparse
import atexit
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


def nifi_order(jars, nars, files):
    """javac classpath order of a NiFi tree as its class loaders resolve a class (parent first): the jars outside the .nar files (lib/, the system class loader),
    then for each .nar that holds a compiled class its Nar-Dependency-Id chain from the top ancestor down to itself, where a chain without a dependency ends at
    the jetty nar (NiFi 0.x makes nifi-jetty-bundle the parent of every nar without one), then every other .nar in file-name order.
    Before (2026-12-23) the nar jars were sorted by their random temporary dir names: NiFi ships servlet-api 2.5 (flume / hadoop nars) and 3.1 (jetty nar), and a
    patched HandleHttpRequest (getDispatcherType, servlet 3) compiled or not by chance."""
    nar_of = {}                                      # jar -> nar temp dir
    for j in jars:
        for st in nars:
            if j.startswith(st + "/"):
                nar_of[j] = st
    meta = {}                                        # nar temp dir -> (Nar-Id, Nar-Dependency-Id)
    for st in nars:
        mf = {}
        try:
            with open(f"{st}/META-INF/MANIFEST.MF", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if ":" in line:
                        k, v = line.split(":", 1)
                        mf[k.strip()] = v.strip()
        except OSError:
            pass
        meta[st] = (mf.get("Nar-Id"), mf.get("Nar-Dependency-Id"))
    by_id = {nid: st for st, (nid, _) in meta.items() if nid}
    jetty = by_id.get("nifi-jetty-bundle")
    owners = []
    for p, _ in files:
        pkg, cls = package_and_class(p)
        entry = (pkg.replace(".", "/") + "/" if pkg else "") + cls + ".class"
        for j in jars:
            st = nar_of.get(j)
            if st and st not in owners:
                try:
                    with zipfile.ZipFile(j) as z:
                        if entry in z.namelist():
                            owners.append(st)
                except (zipfile.BadZipFile, OSError):
                    pass
    order = []
    for st in owners:
        chain, cur = [], st
        while cur and cur not in chain:
            chain.append(cur)
            dep = meta[cur][1]
            cur = by_id.get(dep) if dep else (jetty if cur != jetty else None)
        for c in reversed(chain):
            if c not in order:
                order.append(c)
    order += sorted((st for st in nars if st not in order), key=lambda st: os.path.basename(nars[st]))
    rank = {st: i for i, st in enumerate(order)}
    plain = [j for j in jars if j not in nar_of]
    in_nars = sorted((j for j in jars if j in nar_of), key=lambda j: (rank[nar_of[j]], j))
    return plain + in_nars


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


def readable_zip(path):
    try:
        with zipfile.ZipFile(path) as z:
            z.namelist()
        return True
    except (zipfile.BadZipFile, OSError):
        return False


def loose_class_dirs(root):
    """Directories of loose .class files inside an exploded war / Spring Boot tree."""
    out = []
    for dirpath, dirnames, _ in os.walk(root):
        if dirpath.endswith("/WEB-INF/classes") or dirpath.endswith("/BOOT-INF/classes"):
            out.append(dirpath)
            dirnames[:] = []
    return sorted(out)


def pack_loose(cdir, jar_path):
    """Pseudo jar with the .class files of a loose classes directory (used for the classpath and the class index)."""
    with zipfile.ZipFile(jar_path, "w", zipfile.ZIP_STORED) as z:
        for dirpath, _, names in os.walk(cdir):
            for n in names:
                if n.endswith(".class"):
                    p = f"{dirpath}/{n}"
                    z.write(p, os.path.relpath(p, cdir))


def apply_loose(cdir, replace, remove):
    for n in remove:
        try:
            os.remove(f"{cdir}/{n}")
        except FileNotFoundError:
            pass
    for n, data in replace.items():
        p = f"{cdir}/{n}"
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f:
            f.write(data)


def repack_archive(archive, stage):
    """Writes `archive` (.war/.jar) again from the unpacked tree `stage`: original entry order, original compression and attributes of every entry; removed files are dropped, new files appended."""
    fd, tmp = tempfile.mkstemp(suffix=os.path.splitext(archive)[1], dir=os.path.dirname(archive))
    os.close(fd)
    seen = set()
    with zipfile.ZipFile(archive) as zin, zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as zout:
        for info in zin.infolist():
            n = info.filename
            if n.endswith("/"):
                zout.writestr(info, b"")
                continue
            if re.match(r"META-INF/[^/]+\.(SF|RSA|DSA|EC)$", n):
                seen.add(n)          # a signed war (Jenkins) fails with `SHA-256 digest error` once an entry changed: signature files are dropped like for a changed jar
                continue
            p = f"{stage}/{n}"
            if not os.path.isfile(p):
                continue
            seen.add(n)
            zi = zipfile.ZipInfo(n, date_time=info.date_time)
            zi.compress_type = info.compress_type
            zi.external_attr = info.external_attr
            zout.writestr(zi, read(p))
        for dirpath, _, names in os.walk(stage):
            for fn in names:
                p = f"{dirpath}/{fn}"
                rel = os.path.relpath(p, stage)
                if rel not in seen:
                    zout.write(p, rel)
    mode = os.stat(archive).st_mode
    os.replace(tmp, archive)
    os.chmod(archive, mode)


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
    archive = stage = None
    if rec.get("swap_dirs"):
        roots = [f"/work/{d}" for d in rec["swap_dirs"]]
        for r_ in roots:
            if not os.path.isdir(r_):
                die(3, f"{r_} missing: run `sc.py reset` first (swap_dirs of recipe.json)")
    elif os.path.isdir(dist_root):
        roots = [dist_root]
    elif os.path.isfile(dist_root) and dist_root.endswith((".war", ".jar")):
        archive = dist_root
        stage = tempfile.mkdtemp(prefix="sc_arch_", dir="/tmp")
        atexit.register(shutil.rmtree, stage, True)
        with zipfile.ZipFile(archive) as z_:
            z_.extractall(stage)
        roots = [stage]
    else:
        die(3, f"{dist_root} missing: run `sc.py reset` first")
    if a.variant == "patched" and not (a.patched_dir and os.path.isdir(a.patched_dir)):
        die(3, "--patched-dir DIR is required for the patched variant")
    files = choose_files(rec, src_root, a.variant, a.patched_dir)
    if not files:
        die(3, "no .java file differs from the pristine source: nothing to compile")
    for p, rel in files:
        if not os.path.exists(p):
            die(3, f"source file missing: {p}")
    jars = []
    for r_ in roots:
        jars += all_jars(r_)
    # NiFi .nar files (zip archives of jars under META-INF/bundled-dependencies/): unpacked to a temporary tree so that their jars are on the compile classpath and
    # can be swapped into; a changed .nar is written again like a .war. The server unpacks the .nar files to work/nar/ at boot, which `reset` removed.
    nars = {}
    for r_ in roots:
        for dirpath, _, names in os.walk(r_):
            for n in sorted(names):
                if n.endswith(".nar"):
                    nar = f"{dirpath}/{n}"
                    st = tempfile.mkdtemp(prefix="sc_nar_", dir="/tmp")
                    atexit.register(shutil.rmtree, st, True)
                    with zipfile.ZipFile(nar) as z_:
                        z_.extractall(st)
                    nars[st] = nar
                    jars += all_jars(st)
    # recipe "nested_wars": [paths relative to /work of .war files INSIDE the distribution tree that the server deploys, e.g. Solr's example/webapps/solr.war].
    # Opt-in per target (added 2026-12-22 for 14_Solr, where the server runs the core jar of solr.war and the swap went only into the unused dist/ copy):
    # each listed war is unpacked to a temporary tree, its WEB-INF/lib jars and WEB-INF/classes are swapped into like the jars of the tree, and a changed war is written
    # again with the same entry order and compression. Its jars come AFTER the jars of the tree on the javac classpath, so the compile of every other target is unchanged.
    wars = {}
    war_jars = []
    for rel in rec.get("nested_wars") or []:
        war = f"/work/{rel}"
        if not os.path.isfile(war):
            die(3, f"{war} missing (nested_wars of recipe.json): run `sc.py reset` first")
        st = tempfile.mkdtemp(prefix="sc_war_", dir="/tmp")
        atexit.register(shutil.rmtree, st, True)
        with zipfile.ZipFile(war) as z_:
            z_.extractall(st)
        wars[st] = war
        war_jars += all_jars(st)
    pseudo = {}
    pdir = tempfile.mkdtemp(prefix="sc_loose_", dir="/tmp")
    atexit.register(shutil.rmtree, pdir, True)
    # recipe "flat_jar": true: dist.dir is a single jar with the classes at its top level (a shaded fat jar, no BOOT-INF/WEB-INF), so the root of the unpacked jar
    # is the loose classes directory. Opt-in, only targets that set it (34_SirixDB); without it such a jar gives no class index and an empty classpath.
    if rec.get("flat_jar"):
        if not (archive and archive.endswith(".jar")):
            die(3, "flat_jar of recipe.json needs dist.dir to be a single .jar file")
        flat = [stage]
    else:
        flat = []
    for r_ in roots:
        for k, cdir in enumerate(flat + loose_class_dirs(r_) if r_ == stage else loose_class_dirs(r_)):
            pj = f"{pdir}/loose{len(pseudo)}.jar"
            pack_loose(cdir, pj)
            pseudo[pj] = cdir
            jars.append(pj)
    for st in wars:                                    # loose WEB-INF/classes of a nested war
        for cdir in loose_class_dirs(st):
            pj = f"{pdir}/loose{len(pseudo)}.jar"
            pack_loose(cdir, pj)
            pseudo[pj] = cdir
            war_jars.append(pj)
    skipped_bad = [j for j in jars + war_jars if j not in pseudo and not readable_zip(j)]   # placeholder / truncated jars of a shipped tree (javac would stop with `zip END header not found`)
    jars = sorted(j for j in jars if j not in skipped_bad) + sorted(j for j in war_jars if j not in skipped_bad)
    if nars:
        jars = nifi_order(jars, nars, files)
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
    # compile-only jars that the server provides outside the swapped tree (Tomcat's lib/ with servlet-api for a webapp in swap_dirs): on the classpath after the
    # distribution jars, never indexed, so nothing is swapped into them
    cp_only = []
    for d in rec.get("compile_classpath_dirs") or []:
        if not os.path.isdir(f"/work/{d}"):
            die(3, f"/work/{d} missing: run `sc.py reset` first (compile_classpath_dirs of recipe.json)")
        cp_only += [j for j in all_jars(f"/work/{d}") if readable_zip(j)]
    cmd = [javac, "-nowarn", "-proc:none", "-encoding", "UTF-8", "--release", str(release), "-cp", ":".join(jars + cp_only + (all_jars(a.extra_libs_dir) if a.extra_libs_dir and os.path.isdir(a.extra_libs_dir) else [])), "-d", out] + [p for p, _ in files]
    sp = rec.get("evaluate_sourcepath") or []
    if sp:
        # compile-time types that exist only as source (Derby's constants-only interfaces such as SQLState are inlined by its build and left out of the shipped jars):
        # javac reads them from these source directories; -implicit:none keeps their classes out of the output, so only the compiled files are swapped
        cmd[1:1] = ["-sourcepath", ":".join(f"{src_root}/{d}" for d in sp), "-implicit:none"]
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
    res = {"variant": a.variant, "extra_libs_skipped_unreadable": skipped_libs, "dist_jars_skipped_unreadable": [os.path.relpath(j, "/work") if j.startswith("/work/") else j for j in skipped_bad], "extra_libs": len(all_jars(a.extra_libs_dir)) if a.extra_libs_dir and os.path.isdir(a.extra_libs_dir) else 0, "files": [rel for _, rel in files], "release": release, "original_class_major": major, "compile_s": round(compile_s, 2),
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
    # every compiled file that exists in the pristine source must have its class in some jar of the run tree; otherwise the swap would only add an unused copy
    missing = []
    for p, rel in files:
        if os.path.exists(f"{src_root}/{rel}"):
            pk, cl = package_and_class(p)
            entry = (pk.replace(".", "/") + "/" if pk else "") + cl + ".class"
            if entry not in idx:
                missing.append(entry)
    if missing:
        res["status"] = "class_not_in_dist"
        res["missing_classes"] = missing
        json.dump(res, open(f"/logs/build/{a.variant}.json", "w"), indent=1)
        die(3, f"no jar of the run tree contains {missing}: the server would never load the compiled classes (archive format not handled?)")
    new_only = [n for n in produced if n not in idx]
    if new_only:
        home = holders[0] if holders else (jars[0] if jars else None)
        if home is None:
            die(3, "no jar to hold the new classes")
        homes = [home]
        if wars and holders:                           # nested_wars: the class lives in the tree and in the war; new classes go to every jar that holds the first class
            homes = list(dict.fromkeys(holders))
        for n in new_only:
            for h in homes:
                per_jar.setdefault(h, {"replace": {}, "remove": set()})["replace"][n] = produced[n]
    if not per_jar:
        die(3, "no jar of the run tree contains the compiled classes: wrong source tree or wrong target?")
    changed, sigs, changed_nars, changed_wars = [], 0, set(), set()
    for j, d in sorted(per_jar.items()):
        if j in pseudo:
            apply_loose(pseudo[j], d["replace"], d["remove"])
            name = os.path.relpath(pseudo[j], stage if stage else "/work") + "/ (loose classes)"
        else:
            sigs += rewrite_jar(j, d["replace"], d["remove"])
            name = os.path.relpath(j, stage if stage else "/work")
        nst = next((s for s in nars if j.startswith(s + "/")), None)
        if nst:
            changed_nars.add(nst)
            name = os.path.relpath(nars[nst], "/work") + "!/" + os.path.relpath(j, nst)
        wst = next((s for s in wars if j.startswith(s + "/") or (j in pseudo and pseudo[j].startswith(s + "/"))), None)
        if wst:
            changed_wars.add(wst)
            name = os.path.relpath(wars[wst], "/work") + "!/" + os.path.relpath(pseudo.get(j, j), wst)
        changed.append({"jar": (os.path.basename(archive) + "!/" + name) if archive else name, "replaced": len(d["replace"]), "removed": len(d["remove"])})
    for nst in sorted(changed_nars):
        repack_archive(nars[nst], nst)
    for wst in sorted(changed_wars):
        repack_archive(wars[wst], wst)
    if archive:
        repack_archive(archive, stage)
    shutil.rmtree(out, ignore_errors=True)
    res.update({"status": "swapped", "classes_produced": len(produced), "new_classes": len(new_only), "jars_changed": changed, "signature_files_dropped": sigs,
                "total_s": round(time.time() - t_all, 2)})
    json.dump(res, open(f"/logs/build/{a.variant}.json", "w"), indent=1)
    print(json.dumps({k: res[k] for k in ("variant", "files", "release", "compile_s", "classes_produced", "jars_changed", "status")}, indent=1), flush=True)


if __name__ == "__main__":
    main()
