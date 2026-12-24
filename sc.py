#!/usr/bin/env python3
"""MELT_bench_static_compare: set up a buggy server version in its own container, compile (patched) source into it, and run the exhaustion scenario until EMFILE.

Per target one container `sc_<number>_<name>` (image sc-runtime:1). Host needs only python3 and the docker CLI. Layout (all under this directory, created on demand):
  targets/<t>/       recipe.json (pinned downloads, leak files, run settings), boot.sh, fetch.sh, triggers.json, driver/ ...   (tracked)
  .cache/            downloads                       pristine/<t>   shipped distribution, never run     src/<t>   source tree of the bug version
  work/<t>           run tree (a copy of pristine, mounted at /work; `reset` recreates it)           logs/<t>   server and run logs (mounted at /logs)
  results/           one directory per run, INDEX.md

Typical use (see README.md):
  sc.py image                                     build the image once
  sc.py fetch 6                                   download distribution and source (checksummed), set the target up
  sc.py baseline 6                                reference runs: original jars -> EMFILE at N triggers; rebuilt unpatched jars -> must reproduce it (control)
  sc.py evaluate 6 --patched-dir DIR              patched source -> compile -> swap -> same scenario -> PASS when EMFILE does not occur and the fd growth is gone
  sc.py jdk-emfile                                download, patch and build the EMFILE-note JDKs once (tools/jdk-emfile/jdk/<v>L)
  sc.py arodnap-input 22 --jar G:A:V --check      Arodnap build input of a module-build target (recipe arodnap.module_build), with a build test
  sc.py pipeline -j 4 --jobs-arodnap 4            baseline -> oracle -> evaluate of the Arodnap patch for every ready target, Arodnap in parallel (resumable)
Single steps: up, reset, build, boot, exhaust, stop, status, rm, src-path, list.
Target = number (6), name (Jena) or directory name (6_Jena).
"""
import argparse
import csv
import datetime
import glob
import io
import json
import math
import os
import re
import shlex
import shutil
import subprocess
import sys
import zipfile
import threading
import time

ROOT = os.path.dirname(os.path.abspath(__file__))
IMAGE = "sc-runtime:1"
PAPER_IMAGE = "sc-arodnap-paper:1"            # PAPER version of Arodnap (artifact code, Java 11): image/Dockerfile.arodnap_paper
PAPER_COMMIT = "artifact zenodo 17211684"     # provenance: third_party/arodnap_paper/SOURCE.txt
PAPER_SRC = f"{ROOT}/third_party/arodnap_paper"   # verbatim copy of /workspace/code of the paper artifact (binaries: fetch_binaries.py)
JDKBUILD_IMAGE = "sc-jdkbuild:1"             # build image of the EMFILE-note JDKs (image/Dockerfile.jdkbuild, `sc.py jdk-emfile`)
TOOL_IMAGE = "sc-arodnap:1"                 # image of the static analysis + patch tool (image/Dockerfile.arodnap); never runs a server
ARODNAP_VERSION = "0.1.0"
ARODNAP_ZIP_URL = f"https://github.com/typetools/arodnap/releases/download/v{ARODNAP_VERSION}/arodnap-{ARODNAP_VERSION}-bin.zip"
ARODNAP_ZIP_SHA256 = "3e30829128ff9cb61f03fc973d918adc7e6b02014c64e6e046c735b3ec6e9047"
FD_LIMIT = 1024


# ------------------------------------------------------------------ small helpers
def log(msg):
    print(f"[{datetime.datetime.now():%H:%M:%S}] {msg}", flush=True)


def run(cmd, check=True, capture=True, timeout=None, input=None):
    r = subprocess.run(cmd, capture_output=capture, text=True, timeout=timeout, input=input)
    if check and r.returncode != 0:
        raise SystemExit(f"command failed ({r.returncode}): {' '.join(shlex.quote(c) for c in cmd)}\n{(r.stdout or '')[-1500:]}{(r.stderr or '')[-1500:]}")
    return r


def host_path(p):
    """Host path of a path of this process. In a DooD working container (docker socket mounted) bind mounts need the host side of our own mounts."""
    p = os.path.realpath(p)
    if os.environ.get("SC_HOST_ROOT"):
        return os.environ["SC_HOST_ROOT"].rstrip("/") + p[len(ROOT):] if p.startswith(ROOT) else p
    if not os.path.exists("/.dockerenv"):
        return p
    r = run(["docker", "inspect", os.uname().nodename, "--format", "{{json .Mounts}}"], check=False)
    if r.returncode != 0:
        return p
    best = None
    for m in json.loads(r.stdout or "[]"):
        d = m["Destination"].rstrip("/")
        if (p == d or p.startswith(d + "/")) and (best is None or len(d) > len(best[0])):
            best = (d, m["Source"].rstrip("/"))
    return best[1] + p[len(best[0]):] if best else p


def targets():
    return sorted((n for n in os.listdir(f"{ROOT}/targets") if os.path.isdir(f"{ROOT}/targets/{n}") and n.split("_", 1)[0].isdigit()), key=lambda n: int(n.split("_", 1)[0]))      # targets/ also holds STATUS.md


def resolve(key):
    key = str(key)
    for n in targets():
        num, name = n.split("_", 1)
        if key in (n, num, name):
            return n
    raise SystemExit(f"unknown target {key!r}; known: {', '.join(targets())}")


def recipe(t):
    return json.load(open(f"{ROOT}/targets/{t}/recipe.json"))


def scenario(t):
    return json.load(open(f"{ROOT}/targets/{t}/scenario.json"))


def cname(t):
    return f"sc_{t}"


def dirs(t):
    return {k: f"{ROOT}/{k}/{t}" for k in ("pristine", "src", "work", "logs")}


def container_state(t):
    r = run(["docker", "inspect", "-f", "{{.State.Status}}", cname(t)], check=False)
    return r.stdout.strip() if r.returncode == 0 else None


def dx(t, cmd, env=None, check=True, capture=True, timeout=None):
    """docker exec into the target container."""
    c = ["docker", "exec"]
    for k, v in (env or {}).items():
        c += ["-e", f"{k}={v}"]
    return run(c + [cname(t)] + cmd, check=check, capture=capture, timeout=timeout)


def jdk_env(t):
    v = str(recipe(t)["jdk"])
    return {"JDK_HOME": f"/usr/lib/jvm/java-{v}-openjdk-amd64", "JDK_VERSION": v}


EMFILE_JDK_ROOT_DEFAULT = f"{ROOT}/tools/jdk-emfile/jdk"   # <jdk>L = the EMFILE-note JDKs (tools/jdk-emfile/build.sh <jdk>L, or unpack a copy there; not tracked by git)


def emfile_jdk_root():
    """Root of the patched (EMFILE note) JDKs. Required since 2026-12-22 (user decision): SC counts only a real EMFILE, the same rule as MELT_bench."""
    return os.environ.get("SC_EMFILE_JDK_ROOT", EMFILE_JDK_ROOT_DEFAULT)


def require_note_jdk(t):
    """Abort unless the container's JDK (JDK_HOME) is the patched one. Mounts are fixed at creation: an older container has the stock JDK and must be recreated
    (`sc.py rm T --yes && sc.py up T`; work/, logs/, pristine/ stay on the host)."""
    root = emfile_jdk_root()
    v = str(recipe(t)["jdk"])
    if not os.path.isfile(f"{root}/{v}L/lib/libjava.so"):
        raise SystemExit(f"{t}: patched JDK {root}/{v}L missing (build it: tools/jdk-emfile/build.sh {v}L, or unpack a copy into {root}/, see README; SC_EMFILE_JDK_ROOT overrides the root)")
    home = jdk_env(t)["JDK_HOME"]
    r = dx(t, ["grep", "-c", "EMFILE_NOTE_FILE", f"{home}/lib/libjava.so"], check=False)
    if r.returncode != 0:
        raise SystemExit(f"{t}: {home} in container {cname(t)} is the stock JDK (no EMFILE note). Recreate the container: sc.py rm {t} --yes && sc.py up {t}")


# ------------------------------------------------------------------ commands
def cmd_image(a):
    run(["docker", "build", "-t", IMAGE, f"{ROOT}/image"], capture=False)


def note_jdk_ok(d):
    lj = f"{d}/lib/libjava.so"
    return os.path.isfile(lj) and b"EMFILE_NOTE_FILE" in open(lj, "rb").read()


def cmd_jdk_emfile(a):
    """Download the pinned OpenJDK source of each version, apply the EMFILE-note patch, build and verify it, deploy to <root>/<v> (tools/jdk-emfile/build.sh,
    run in a container of image/Dockerfile.jdkbuild). Default versions: the <jdk>L of every target. Downloads stay in tools/jdk-emfile/dl, build trees in src/."""
    vers = a.versions or sorted({f"{recipe(t)['jdk']}L" for t in targets()}, key=lambda v: int(v.rstrip("L")))
    for v in vers:
        if v not in ("11L", "17L", "21L", "25L"):
            raise SystemExit(f"unknown version {v} (11L, 17L, 21L, 25L)")
    root = os.path.realpath(emfile_jdk_root())
    tools = f"{ROOT}/tools/jdk-emfile"
    todo = []
    for v in vers:
        if note_jdk_ok(f"{root}/{v}"):
            log(f"jdk-emfile {v}: {root}/{v} is there (EMFILE note code present), skipped")
        elif os.path.exists(f"{root}/{v}"):
            raise SystemExit(f"{root}/{v} exists but is not a patched JDK: remove it first (containers that mount it must be recreated afterwards)")
        else:
            todo.append(v)
    if not todo:
        return
    if run(["docker", "image", "inspect", IMAGE], check=False).returncode != 0:
        raise SystemExit(f"image {IMAGE} missing: run `sc.py image` first")
    if a.rebuild_image or run(["docker", "image", "inspect", JDKBUILD_IMAGE], check=False).returncode != 0:
        run(["docker", "build", "-t", JDKBUILD_IMAGE, "-f", f"{ROOT}/image/Dockerfile.jdkbuild", f"{ROOT}/image"], capture=False)
    os.makedirs(root, exist_ok=True)
    jobs = str(a.jobs or min(os.cpu_count() or 4, 96))
    for v in todo:
        log(f"jdk-emfile {v}: fetch, patch, build ({jobs} jobs), deploy to {root}/{v}, verify")
        cmd = ["docker", "run", "--rm", "--name", f"sc-jdkbuild-{v}", "-e", f"JOBS={jobs}", "-e", f"DEST=/jdk-out/{v}",
               "-e", "NOTE_READER=/sc-lib/sc_emfile_note.py", "-v", f"{host_path(tools)}:/jdk-emfile", "-v", f"{host_path(root)}:/jdk-out",
               "-v", f"{host_path(ROOT + '/lib')}:/sc-lib:ro", JDKBUILD_IMAGE, "bash", "/jdk-emfile/build.sh", v]
        r = run(cmd, capture=False, check=False)
        if r.returncode != 0 or not note_jdk_ok(f"{root}/{v}"):
            raise SystemExit(f"jdk-emfile {v} failed (exit {r.returncode}); the build tree stays in {tools}/src/{v}, rerun after fixing (finished steps are skipped)")
        log(f"jdk-emfile {v}: OK ({root}/{v}/BUILD_INFO)")
    log("containers created before the JDK was in place still have the stock JDK: sc.py rm T --yes && sc.py up T")


def cmd_list(a):
    for t in targets():
        r = recipe(t)
        res = f"{ROOT}/results/{t}/reference.json"
        ref = json.load(open(res)) if os.path.exists(res) else None
        print(f"{t:<14} jdk {r['jdk']:<3} {r['resource_class']:<10} container {container_state(t) or '-':<8} "
              f"{'reference [' + ref.get('criterion', 'fd') + ' rule]: EMFILE at ' + str(ref['original']['emfile_at_completed']) + ' triggers (' + ref['control_verdict'] + ')' if ref else 'no reference yet'}")


def cmd_up(a):
    t = resolve(a.target)
    return up(t)


def up(t, emfile_root=None):
    for d in dirs(t).values():
        os.makedirs(d, exist_ok=True)
    os.makedirs(f"{ROOT}/.cache", exist_ok=True)
    st = container_state(t)
    if st == "running":
        return
    if st:
        run(["docker", "start", cname(t)])
        return
    sc = scenario(t)
    d = dirs(t)
    cmd = ["docker", "run", "-d", "--name", cname(t), "--init", "--label", "sc=1", "-w", "/work",
           "-v", f"{host_path(d['work'])}:/work", "-v", f"{host_path(d['logs'])}:/logs", "-v", f"{host_path(d['pristine'])}:/pristine",
           "-v", f"{host_path(d['src'])}:/src", "-v", f"{host_path(ROOT + '/.cache')}:/cache",
           "-v", f"{host_path(ROOT + '/targets/' + t)}:/scenario:ro", "-v", f"{host_path(ROOT + '/lib')}:/sc:ro",
           "-e", f"ROLE=base", "-e", f"SCENARIO={t}", "-e", "SC_CACHE=/cache"]
    for k, v in jdk_env(t).items():
        cmd += ["-e", f"{k}={v}"]
    for h in (recipe(t).get("docker") or {}).get("add_host", []):        # names the server resolves for itself (HBase: hbase.master.hostname)
        cmd += ["--add-host", h]
    if (sc.get("docker") or {}).get("cgroupns"):
        cmd += ["--cgroupns", sc["docker"]["cgroupns"]]
    for cap in (sc.get("docker") or {}).get("cap_add", []):             # e.g. SYS_PTRACE for targets whose boot.sh / trigger attaches strace
        cmd += ["--cap-add", cap]
    root = emfile_root or emfile_jdk_root()
    if root:
        v = str(recipe(t)["jdk"])
        if os.path.isdir(f"{root}/{v}L"):
            cmd += ["-v", f"{host_path(root + '/' + v + 'L')}:/usr/lib/jvm/java-{v}-openjdk-amd64:ro"]
    r = run(["docker", "image", "inspect", IMAGE], check=False)
    if r.returncode != 0:
        raise SystemExit(f"image {IMAGE} missing: run `sc.py image` first")
    run(cmd + [IMAGE, "sleep", "infinity"])
    log(f"container {cname(t)} created")


def cmd_fetch(a):
    t = resolve(a.target)
    up(t)
    log(f"{t}: fetch (downloads are checksummed; cache {ROOT}/.cache)")
    r = dx(t, ["python3", "-I", "/sc/sc_fetch.py"], env=jdk_env(t), capture=False, check=False)
    if r.returncode:
        raise SystemExit(f"fetch failed for {t}")
    if not os.path.exists(f"{dirs(t)['pristine']}/.sc_fetch_done"):
        raise SystemExit("fetch did not finish")


def reset_tree(t):
    """Stops every process of the container (restart), then recreates /work from /pristine."""
    up(t)
    if not os.path.exists(f"{dirs(t)['pristine']}/.sc_fetch_done"):
        raise SystemExit(f"{t}: not fetched: run `sc.py fetch {t}`")
    run(["docker", "restart", "-t", "5", cname(t)])
    log(f"{t}: copy /pristine to /work")
    dx(t, ["bash", "-c", "rsync -a --delete /pristine/ /work/"])
    dx(t, ["bash", "-c", "rm -rf /logs/build /build"])


def cmd_reset(a):
    reset_tree(resolve(a.target))


def eval_deps_stage(t):
    """Directory of the Maven compile classpath jars of target t (cached in .cache/evaldeps/<t>/jars; resolved once with the same build fixes as the Arodnap run).
    Used only by the evaluate compile-swap (recipe key evaluate_deps: maven): a patch that touches a file with provided-scope dependencies cannot be compiled from the shipped jars alone.
    Maven runs in the source root, or in recipe key evaluate_deps_dir (relative to it) when the root has no pom.xml (e.g. 65: src/pom.xml; its module src/core/servicemix-core).
    In one module dir only dependency:build-classpath runs: `compile` (there for the reactor of a root build) made the old compiler plugin of 65 compile with -source 5, which JDK 17 refuses."""
    base = f"{ROOT}/.cache/evaldeps/{t}"
    stage = f"{base}/jars"
    if os.path.isdir(stage) and os.listdir(stage):
        return stage
    ac = recipe(t).get("arodnap") or {}
    margs = " ".join(shlex.quote(x) for x in re.findall(r"--build-args=(\S+)", ac.get("args", "")))
    run(["rm", "-rf", base])
    for d in (f"{base}/deps", stage, f"{ROOT}/.cache/m2"):
        os.makedirs(d, exist_ok=True)
    run(["rsync", "-a", src_root_host(t) + "/", f"{base}/src/"])
    prep = f"{ROOT}/targets/{t}/arodnap_prepare.sh"
    pre = "bash /scenario/arodnap_prepare.sh && " if os.path.exists(prep) else ""
    sub = recipe(t).get("evaluate_deps_dir") or "."
    if not os.path.isfile(f"{base}/src/{sub}/pom.xml"):
        raise SystemExit(f"{t}: no pom.xml in {sub}/ of the source tree: set recipe.json evaluate_deps_dir to the module directory that has one")
    inner = (f"cd /w && {pre}cd /w/{shlex.quote(sub)} && mvn -B -q -Dmaven.main.skip=true -Dmaven.test.skip=true -Dmaven.antrun.skip=true {margs} {'compile ' if sub == '.' else ''}dependency:build-classpath -Dmdep.outputFile=target/cp.txt "
             f"-DfailIfNoCompatibleModules=false ; find /w -path '*/target/cp.txt' | xargs cat | tr ':' '\\n' | grep '[.]jar$' | sort -u > /deps/jars.list; wc -l /deps/jars.list")
    dcmd = ["docker", "run", "--rm", "-e", f"JAVA_HOME=/usr/lib/jvm/java-{ac.get('jdk', '17')}-openjdk-amd64", "-v", f"{host_path(base + '/src')}:/w", "-v", f"{host_path(base + '/deps')}:/deps",
            "-v", f"{host_path(ROOT + '/.cache/m2')}:/root/.m2", "-v", f"{host_path(ROOT + '/targets/' + t)}:/scenario:ro", TOOL_IMAGE, "bash", "-c", inner]
    log(f"{t}: resolving the Maven compile classpath for the evaluate build; log {base}/deps.log")
    with open(f"{base}/deps.log", "w") as lf:
        subprocess.run(dcmd, stdout=lf, stderr=subprocess.STDOUT)
    n = 0
    seen = set()
    for line in open(f"{base}/deps/jars.list"):
        j = line.strip()
        if not j.startswith("/root/.m2/"):
            continue
        h = ROOT + "/.cache/m2/" + j[len("/root/.m2/"):]
        if os.path.exists(h) and os.path.basename(h) not in seen:
            seen.add(os.path.basename(h))
            shutil.copy2(h, f"{stage}/{os.path.basename(h)}")
            n += 1
    if n == 0:
        raise SystemExit(f"{t}: no Maven compile jars resolved (see {base}/deps.log)")
    log(f"{t}: {n} compile-time jars staged in {stage}")
    return stage


def build(t, variant, patched_dir=None):
    """compile + swap; returns the build result dict. Raises SystemExit(2) semantics through the return code."""
    if variant == "patched":
        if not patched_dir or not os.path.isdir(patched_dir):
            raise SystemExit("--patched-dir DIR (an existing directory) is required")
        dx(t, ["bash", "-c", "rm -rf /build/patched && mkdir -p /build"])
        run(["docker", "cp", os.path.abspath(patched_dir) + "/.", f"{cname(t)}:/build/patched"])
    cmd = ["python3", "-I", "/sc/sc_build.py", "--variant", variant] + (["--patched-dir", "/build/patched"] if variant == "patched" else [])
    if recipe(t).get("evaluate_deps") == "maven":                # both variants: the rebuild control needs the same compile-time dependencies as the patched build
        stage = eval_deps_stage(t)                              # compile-time jars of the project that the shipped distribution lacks (provided scope), appended to the javac classpath only
        dx(t, ["bash", "-c", "rm -rf /build/extra_libs && mkdir -p /build/extra_libs"])
        run(["docker", "cp", stage + "/.", f"{cname(t)}:/build/extra_libs"])
        cmd += ["--extra-libs-dir", "/build/extra_libs"]
    r = dx(t, cmd, env=jdk_env(t), check=False)
    out = f"{dirs(t)['logs']}/build/{variant}.json"
    res = json.load(open(out)) if os.path.exists(out) else {"status": "no_result", "javac_output_tail": (r.stderr or "")[-1500:]}
    res["exit"] = r.returncode
    if r.returncode != 0 and not res.get("javac_output_tail"):
        res["javac_output_tail"] = (r.stderr or "")[-1500:]
    return res


def cmd_build(a):
    t = resolve(a.target)
    res = build(t, a.variant, a.patched_dir)
    print(json.dumps(res, indent=1)[:3000])
    sys.exit(res["exit"])


def health_ok(t):
    sc = scenario(t)
    h = sc.get("health") or {"kind": "tcp", "port": sc["port"]}
    if h["kind"] == "http":
        py = ("import urllib.request,sys\ntry:\n r=urllib.request.urlopen(%r,timeout=3); sys.exit(0 if r.status in %r else 1)\n"
              "except Exception as e:\n sys.exit(0 if getattr(e,'code',None) in %r else 1)\n") % (h["url"], tuple(h.get("ok_codes", [200])), tuple(h.get("ok_codes", [200])))
    elif h["kind"] == "tcp":
        py = "import socket,sys\ns=socket.socket();s.settimeout(3)\ntry:\n s.connect(('127.0.0.1',%d))\nexcept Exception:\n sys.exit(1)\n" % h.get("port", sc["port"])
    else:
        return True
    return dx(t, ["python3", "-c", py], check=False).returncode == 0


def boot(t, run_name, fd=FD_LIMIT):
    sc = scenario(t)
    env = dict(jdk_env(t))
    if emfile_jdk_root():
        env["EMFILE_NOTE_FILE"] = f"/logs/notes/{run_name}/emfile_note"
        dx(t, ["mkdir", "-p", f"/logs/notes/{run_name}"])
    timeout = int(sc.get("boot_timeout", 600))
    log(f"{t}: boot.sh baseline {fd} (timeout {timeout} s)")
    t0 = time.time()
    r = dx(t, ["bash", "-c", f"cd /work && timeout {timeout} bash /scenario/boot.sh baseline {fd} < /dev/null >> /logs/boot.log 2>&1; echo $?"], env=env, check=False)
    code = int(r.stdout.strip().splitlines()[-1]) if r.stdout.strip() else -1
    deadline = time.time() + int(sc.get("check_wait", 120))
    ok = health_ok(t)
    while not ok and code == 0 and time.time() < deadline:
        time.sleep(3)
        ok = health_ok(t)
    tail = dx(t, ["bash", "-c", "tail -n 12 /logs/boot.log 2>/dev/null"], check=False).stdout
    info = {"boot_exit": code, "healthy": ok, "boot_seconds": round(time.time() - t0, 1), "boot_log_tail": tail[-1200:]}
    prep = sc.get("prepare")
    if ok and prep:
        # scenario.json "prepare" (same meaning as in MELT_bench): a command (string or argv list) run once in the container after the health check and before the first trigger
        # (create a topic or processor, upload an object, wait until the JVM start-up is over). Not part of any measurement. A failing prepare ends the run as BOOT_FAILED.
        import shlex
        line = prep if isinstance(prep, str) else " ".join(shlex.quote(x) for x in prep)
        pt = int(sc.get("prepare_timeout", 600))
        t1 = time.time()
        log(f"{t}: prepare ({pt} s): {line}")
        r = dx(t, ["bash", "-c", f"cd /work && timeout {pt} bash -c {shlex.quote(line)} < /dev/null >> /logs/prepare.log 2>&1; echo $?"], env=env, check=False)
        pcode = int(r.stdout.strip().splitlines()[-1]) if r.stdout.strip() else -1
        ptail = dx(t, ["bash", "-c", "tail -n 8 /logs/prepare.log 2>/dev/null"], check=False).stdout
        info["prepare"] = {"exit": pcode, "seconds": round(time.time() - t1, 1), "log_tail": ptail[-800:]}
        info["healthy"] = ok = pcode == 0
        log(f"{t}: prepare exit {pcode}, {info['prepare']['seconds']} s")
    return info


def cmd_boot(a):
    t = resolve(a.target)
    info = boot(t, a.run or "boot")
    print(json.dumps(info, indent=1))
    sys.exit(0 if info["healthy"] else 1)


def exhaust(t, run_name, max_triggers=None, sessions=None, no_stop=False, max_seconds=0):
    cmd = ["python3", "-I", "/sc/sc_exhaust.py", "--run", run_name, "--fd-limit", str(FD_LIMIT), "--criterion", "real"]   # real EMFILE only (2026-12-22)
    if max_triggers:
        cmd += ["--max-triggers", str(max_triggers)]
    if sessions:
        cmd += ["--sessions", str(sessions)]
    if no_stop:
        cmd += ["--no-stop-on-emfile"]
    if max_seconds:
        cmd += ["--max-seconds", str(max_seconds)]
    env = dict(jdk_env(t))
    if emfile_jdk_root():
        env["EMFILE_NOTE_FILE"] = f"/logs/notes/{run_name}/emfile_note"
    r = dx(t, cmd, env=env, capture=False, check=False)
    out = f"{dirs(t)['logs']}/exhaust/{run_name}/result.json"
    if not os.path.exists(out):
        raise SystemExit(f"{t}: exhaustion run produced no result (exit {r.returncode}); look into {dirs(t)['logs']}/exhaust/{run_name}/ and {dirs(t)['logs']}/boot.log")
    return json.load(open(out))


def save_run(t, run_name, extra):
    """Copies the result files of a run to results/<t>/<run>/ and adds the extra info; appends an INDEX row."""
    dst = f"{ROOT}/results/{t}/{run_name}"
    os.makedirs(dst, exist_ok=True)
    src = f"{dirs(t)['logs']}/exhaust/{run_name}"
    for f in ("result.json", "fd_series.csv", "failures.log"):
        if os.path.exists(f"{src}/{f}"):
            run(["cp", f"{src}/{f}", f"{dst}/{f}"])
    bsrc = f"{dirs(t)['logs']}/build"
    if os.path.isdir(bsrc):
        run(["cp", "-r", bsrc, f"{dst}/build"], check=False)
    json.dump(extra, open(f"{dst}/summary.json", "w"), indent=1)
    idx = f"{ROOT}/results/INDEX.md"
    if not os.path.exists(idx):
        with open(idx, "w") as f:
            f.write("# MELT_bench_static_compare results\n\n| date | target | run | summary |\n|---|---|---|---|\n")
    with open(idx, "a") as f:
        f.write(f"| {datetime.date.today()} | {t} | `{run_name}` | {extra.get('line', '')} |\n")
    return dst


def cmd_exhaust(a):
    t = resolve(a.target)
    up(t)
    run_name = a.run or f"exhaust_{t}_{datetime.datetime.now():%Y%m%d_%H%M%S}"
    if not a.no_boot:
        info = boot(t, run_name)
        if not info["healthy"]:
            print(info["boot_log_tail"])
            raise SystemExit(f"{t}: boot failed")
    res = exhaust(t, run_name, a.max_triggers, a.sessions, a.no_stop_on_emfile, a.max_seconds)
    save_run(t, run_name, {"line": f"EMFILE {res['emfile_signal']} at {res['emfile_first_done']}, growth {res['fd_growth_per_trigger']}/trigger", "result": res})


def cmd_stop(a):
    t = resolve(a.target)
    if container_state(t) == "running":
        run(["docker", "stop", "-t", "5", cname(t)])


def cmd_rm(a):
    t = resolve(a.target)
    if not a.yes:
        raise SystemExit("give --yes to remove the container (files under work/, logs/, pristine/ stay)")
    run(["docker", "rm", "-f", cname(t)], check=False)


def cmd_status(a):
    for t in ([resolve(a.target)] if a.target else targets()):
        print(f"{t:<14} container {container_state(t) or '-':<8} fetched {os.path.exists(dirs(t)['pristine'] + '/.sc_fetch_done')}")


def src_root_host(t):
    p = f"{dirs(t)['src']}/.sc_src.json"
    if not os.path.exists(p):
        raise SystemExit(f"{t}: not fetched")
    root = json.load(open(p))["root"]
    return f"{dirs(t)['src']}{root[len('/src'):]}"


def cmd_src_path(a):
    print(src_root_host(resolve(a.target)))


# ------------------------------------------------------------------ pipelines
def cycle(t, tag, variant=None, patched_dir=None, max_triggers=None, sessions=None):
    """reset -> (build) -> boot -> exhaust. Returns (run result, build result, timings)."""
    name = f"{tag}_{t}_{datetime.datetime.now():%Y%m%d_%H%M%S}"
    t0 = time.time()
    reset_tree(t)
    b = None
    tb = 0.0
    if variant:
        t1 = time.time()
        b = build(t, variant, patched_dir)
        tb = time.time() - t1
        log(f"{t}: build {variant}: {b.get('status')} ({tb:.1f} s)")
        if b.get("status") != "swapped":
            return None, b, {"build_s": round(tb, 1)}, name
    require_note_jdk(t)
    info = boot(t, name)
    if not info["healthy"]:
        return {"boot_failed": True, "boot": info}, b, {"build_s": round(tb, 1)}, name
    res = exhaust(t, name, max_triggers, sessions)
    res["boot"] = info
    return res, b, {"build_s": round(tb, 1), "total_s": round(time.time() - t0, 1)}, name


def at(res):
    """Triggers completed when EMFILE was seen (None when it was not)."""
    return res.get("emfile_first_done") if res and res.get("emfile_reached") else None


REF_CRITERION = "real"   # EMFILE rule a reference.json was made under (written into it since 2026-12-24); evaluate refuses any other: fd-rule references (before 2026-12-22) are not comparable


def backup_reference(t, ref_path):
    """Keep the reference.json about to be replaced: results/<t>/reference_history/<mtime>_<criterion>.json (criterion "fd" for files from before the field existed)."""
    if not os.path.exists(ref_path):
        return None
    old = json.load(open(ref_path))
    hdir = f"{os.path.dirname(ref_path)}/reference_history"
    os.makedirs(hdir, exist_ok=True)
    dst = f"{hdir}/{datetime.datetime.fromtimestamp(os.path.getmtime(ref_path)):%Y%m%d_%H%M%S}_{old.get('criterion', 'fd')}.json"
    shutil.copy2(ref_path, dst)
    return dst


def budget_for(n_orig, n_reb):
    """Fixed trigger budget of a target, stored in reference.json: 1.5 x the larger EMFILE point of the two reference runs, rounded UP to 100. evaluate sends this number for every tool."""
    # 0 completed triggers at EMFILE is a valid EMFILE point (it used to be dropped like None, which crashed max() on 64_BookKeeper, 2026-12-21); the budget is at least 100.
    base = max(x for x in (n_orig, n_reb) if x is not None)
    return max(100, int(math.ceil(1.5 * base / 100.0) * 100))


def cmd_baseline(a):
    t = resolve(a.target)
    ref_path = f"{ROOT}/results/{t}/reference.json"
    log(f"{t}: reference run 1/2: original shipped jars")
    r1, _, tm1, n1 = cycle(t, "orig", None, None, a.max_triggers, a.sessions)
    save_run(t, n1, {"line": f"original: EMFILE at {at(r1)}", "result": r1})
    if not r1 or not r1.get("emfile_reached"):
        raise SystemExit(f"{t}: the original build did NOT reach EMFILE within {r1.get('triggers_completed') if r1 else '?'} triggers: fix the scenario first (see results/{t}/{n1})")
    log(f"{t}: reference run 2/2 (control): rebuilt unpatched leak files swapped into the jars")
    r2, b2, tm2, n2 = cycle(t, "rebuilt", "rebuilt", None, a.max_triggers, a.sessions)
    save_run(t, n2, {"line": f"rebuilt control: EMFILE at {at(r2)}", "result": r2, "build": b2})
    n_orig, n_reb = at(r1), at(r2)
    ok = n_reb is not None      # control = the rebuilt build reproduces EMFILE as well. The trigger counts differ between identical runs (20 concurrent sessions, load of the host), so the count is not compared; the ratio is recorded in reference.json
    verdict = "PASS" if ok else "FAIL"
    ref = {"target": t, "criterion": REF_CRITERION, "date": str(datetime.datetime.now()), "original": {"run": n1, "emfile_at_completed": n_orig, "fd_growth_per_trigger": r1.get("fd_growth_per_trigger"),
           "seconds": r1.get("seconds")}, "rebuilt": {"run": n2, "emfile_at_completed": n_reb, "fd_growth_per_trigger": (r2 or {}).get("fd_growth_per_trigger"),
           "compile_s": (b2 or {}).get("compile_s"), "build_status": (b2 or {}).get("status")}, "control_verdict": verdict, "budget_triggers": budget_for(n_orig, n_reb), "rebuilt_over_original": (round(n_reb / n_orig, 2) if n_reb and n_orig else None), "sessions": r1.get("sessions"), "max_triggers_used": r1.get("max_triggers")}
    os.makedirs(os.path.dirname(ref_path), exist_ok=True)
    kept = backup_reference(t, ref_path)
    if kept:
        log(f"{t}: previous reference.json kept as {kept}")
    json.dump(ref, open(ref_path, "w"), indent=1)
    log(f"{t}: control {verdict}: original EMFILE at {n_orig}, rebuilt at {n_reb}")
    if 0 in (n_orig, n_reb):
        log(f"{t}: WARNING: EMFILE before the first completed trigger: the fds may not come from the leak (64_BookKeeper case); check the scenario before using it")
    sys.exit(0 if ok else 1)


def cmd_evaluate(a):
    t = resolve(a.target)
    ref_path = f"{ROOT}/results/{t}/reference.json"
    if not os.path.exists(ref_path):
        raise SystemExit(f"{t}: no reference: run `sc.py baseline {t}` first")
    ref = json.load(open(ref_path))
    if ref.get("criterion", "fd") != REF_CRITERION:
        raise SystemExit(f"{t}: reference.json was made under the EMFILE rule '{ref.get('criterion', 'fd')}', not '{REF_CRITERION}': run `sc.py baseline {t}` again (the old one is kept in reference_history/)")
    if ref["control_verdict"] != "PASS" and not a.force:
        raise SystemExit(f"{t}: the rebuild control did not pass; results of patched runs would mean nothing (use --force to run anyway)")
    patch = getattr(a, "patch", None)
    if patch:                                                    # phase 2 of a tool run: a unified diff against the source root of src/<t>
        if not os.path.exists(patch):
            raise SystemExit(f"{patch}: no such file")
        a.patched_dir = patch_tree(t, patch, f"{ROOT}/results/{t}/_patch_tree_{datetime.datetime.now():%Y%m%d_%H%M%S}")
        log(f"{t}: patch {patch} applied to a copy: {a.patched_dir}")
    elif not a.patched_dir:
        raise SystemExit("give --patched-dir DIR or --patch FILE")
    n_ref = ref["original"]["emfile_at_completed"]
    run_cfg = recipe(t).get("run") or {}
    only_emfile = bool(run_cfg.get("emfile_only_verdict"))       # restart-style trigger (80_Artemis_4): server restarts and ~98% failed triggers are normal, fd growth per trigger is meaningless; the verdict is only "no EMFILE within the budget"
    if a.max_triggers:
        budget = a.max_triggers
    elif a.factor is None and ref.get("budget_triggers"):      # the fixed budget of the target (see budget_for); the same number for every tool and every re-run
        budget = max(int(ref["budget_triggers"]), int(run_cfg.get("min_budget_triggers") or 0))
    else:
        budget = max(math.ceil((a.factor or 1.5) * n_ref), n_ref + 100, int(run_cfg.get("min_budget_triggers") or 0))     # --factor given: at least 100 triggers beyond the reference EMFILE point
    t0 = time.time()
    res, b, tm, name = cycle(t, a.tag or "patched", "patched", a.patched_dir, budget, ref.get("sessions"))
    if b is None or b.get("status") != "swapped":
        verdict = "COMPILE_ERROR" if b and b.get("status") == "compile_error" else "BUILD_FAILED"
        save_run(t, name, {"line": verdict, "build": b, "verdict": verdict})
        print(json.dumps({"target": t, "verdict": verdict, "build": b}, indent=1)[:2500])
        sys.exit(2)
    grow_ref = ref["original"]["fd_growth_per_trigger"] or 0
    grow = res.get("fd_growth_per_trigger")
    if res.get("boot_failed"):
        verdict = "BOOT_FAILED"
    elif res.get("emfile_reached"):
        verdict = "FAIL_EMFILE"
    elif res.get("server_died") and not only_emfile:
        verdict = "FAIL_SERVER_DIED"
    elif res["triggers_completed"] < budget * 0.95:
        verdict = "INCONCLUSIVE_FEW_TRIGGERS"
    elif only_emfile:
        verdict = "PASS"
    elif grow is not None and grow_ref and grow > max(0.1 * grow_ref, 0.15):       # noise floor 0.15 fd/trigger (seen with a correct fix: 0.115 on 18_Hadoop_3, 8 sessions)
        verdict = "FAIL_STILL_LEAKING"
    elif res["triggers_failed"] > 0.05 * res["triggers_completed"]:
        verdict = "INCONCLUSIVE_TRIGGERS_FAILING"
    else:
        verdict = "PASS"
    summary = {"target": t, "verdict": verdict, "triggers_budget": budget, "reference_emfile_at": n_ref, "factor": budget / n_ref,
               "fd_growth_per_trigger_patched": grow, "fd_growth_per_trigger_reference": grow_ref, "triggers_completed": res.get("triggers_completed"),
               "triggers_failed": res.get("triggers_failed"), "emfile_reached": res.get("emfile_reached"), "compile_s": b.get("compile_s"), "build_total_s": b.get("total_s"),
               "files": b.get("files"), "evaluation_total_s": round(time.time() - t0, 1)}
    if patch:
        pfiles = patch_files(patch)
        summary.update({"patch": patch, "patch_files": pfiles, "leak_files_patched": [f for f in recipe(t)["leak_files"] if f in pfiles]})
    summary["line"] = f"{verdict}: growth {grow} vs {grow_ref}, {res.get('triggers_completed')} of {budget} triggers"
    save_run(t, name, dict(summary, result=res, build=b))
    print(json.dumps(summary, indent=1))
    sys.exit(0 if verdict == "PASS" else 1)


def patch_tree(t, pf, tree):
    """Builds `tree` = the files touched by the unified diff `pf`, copied from the pristine source of t and patched (host `patch`, -p1 for a/ b/ headers, else -p0)."""
    root = src_root_host(t)
    run(["rm", "-rf", tree])
    files = patch_files(pf)
    if not files:
        raise SystemExit(f"{pf}: no changed file found in the patch")
    for f in files:
        os.makedirs(os.path.dirname(f"{tree}/{f}"), exist_ok=True)
        if os.path.exists(f"{root}/{f}"):                       # a file the patch adds does not exist in the old source
            run(["cp", f"{root}/{f}", f"{tree}/{f}"])
    strip = "-p1" if re.search(r"(?m)^--- a/", open(pf, errors="replace").read()) else "-p0"
    run(["patch", strip, "-d", tree, "-i", os.path.abspath(pf)])
    return tree


def oracle_tree(t):
    """results/<t>/_oracle_tree/ = the upstream fix (targets/<t>/upstream_fix/fix.patch) applied to the pristine source."""
    pf = f"{ROOT}/targets/{t}/upstream_fix/fix.patch"
    if not os.path.exists(pf):
        raise SystemExit(f"{t}: no upstream fix patch (targets/{t}/upstream_fix/fix.patch)")
    return patch_tree(t, pf, f"{ROOT}/results/{t}/_oracle_tree")


def cmd_oracle(a):
    """Calibration: evaluate the upstream fix of the target. A correct fix must give PASS; anything else points to the tester (or a fix that does not apply)."""
    t = resolve(a.target)
    a.patched_dir = oracle_tree(t)
    a.tag = a.tag or "oracle"
    a.factor, a.max_triggers, a.force = None, None, False                 # the fixed budget of the target (reference.json budget_triggers), as evaluate --patch
    cmd_evaluate(a)


# ------------------------------------------------------------------ static analysis + patch tool (Arodnap), runs OUTSIDE the target containers
def cmd_arodnap_image(a):
    run(["docker", "build", "-f", f"{ROOT}/image/Dockerfile.arodnap", "-t", TOOL_IMAGE, f"{ROOT}/image"], capture=False)


EXT_HOME = os.environ.get("SC_ARODNAP_EXT_HOME") or os.path.join(ROOT, "arodnap_ext", "arodnap-distribution", "target", "arodnap-0.1.0-bin", "arodnap-0.1.0")   # built by third_party/arodnap_ext/build.sh
DEFAULT_XMX = "64g"                                            # heap of every JVM in an Arodnap run (decision 2026-12-15, user): the default 30 GiB heap hid a second tool failure behind the WPI OutOfMemoryError (25_Artemis_3)


def arodnap_home():
    """Host directory of the unpacked Arodnap distribution (downloaded once into .cache/arodnap, sha256 pinned)."""
    base = f"{ROOT}/.cache/arodnap"
    home = f"{base}/dist/arodnap-{ARODNAP_VERSION}"
    if os.path.exists(f"{home}/bin/arodnap"):
        return home
    import hashlib
    import urllib.request
    import zipfile
    os.makedirs(base, exist_ok=True)
    zp = f"{base}/arodnap-{ARODNAP_VERSION}-bin.zip"
    if not os.path.exists(zp):
        log(f"download {ARODNAP_ZIP_URL}")
        urllib.request.urlretrieve(ARODNAP_ZIP_URL, zp)
    sha = hashlib.sha256(open(zp, "rb").read()).hexdigest()
    if sha != ARODNAP_ZIP_SHA256:
        raise SystemExit(f"sha256 of {zp} is {sha}, expected {ARODNAP_ZIP_SHA256}")
    os.makedirs(f"{base}/dist", exist_ok=True)
    zipfile.ZipFile(zp).extractall(f"{base}/dist")
    run(["chmod", "+x", f"{home}/bin/arodnap"])
    return home


def patch_files(patch_path):
    """Files (paths relative to the source root) that a unified diff changes or adds."""
    files = []
    for m in re.finditer(r"(?m)^\+\+\+ (\S+)", open(patch_path, errors="replace").read()):
        f = m.group(1)
        if f == "/dev/null":
            continue
        files.append(re.sub(r"^b/", "", f))
    return sorted(set(files))


def arodnap_dist_jars(t, dj):
    """recipe arodnap.dist_jars_to: copies every readable jar of pristine/<t> into dj (plain jars flat, jars inside a .nar / .war / Spring Boot jar (BOOT-INF/lib) in dj/<archive name>/); returns the number of jars."""
    os.makedirs(dj, exist_ok=True)
    seen = set()
    skipped = []
    def put(sub, name, data):                                # plain jars flat in the dir, jars of an archive in <dir>/<archive name>/ (NiFi nars bundle different versions of the same library: the build script picks the archives it needs)
        try:                                                 # placeholder / truncated jars of a shipped tree are left out, as sc_build.py does (javac would stop with `zip END header not found`)
            with zipfile.ZipFile(io.BytesIO(data)) as z_:
                z_.namelist()
        except zipfile.BadZipFile:
            skipped.append(f"{sub}/{os.path.basename(name)}".lstrip("./"))
            return
        os.makedirs(f"{dj}/{sub}", exist_ok=True)
        base = os.path.basename(name)
        out = f"{sub}/{base}" if f"{sub}/{base}" not in seen else f"{sub}/{len(seen)}_{base}"
        seen.add(out)
        with open(f"{dj}/{out}", "wb") as fh:
            fh.write(data)
    for dp, _, fns in os.walk(f"{ROOT}/pristine/{t}"):
        for fn in sorted(fns):
            p = os.path.join(dp, fn)
            if fn.endswith(".jar"):
                put(".", fn, open(p, "rb").read())
                try:                                         # Spring Boot fat jar: its dependency jars are nested in BOOT-INF/lib/ (not on a classpath as such)
                    with zipfile.ZipFile(p) as z:
                        for e in z.namelist():
                            if e.startswith("BOOT-INF/lib/") and e.endswith(".jar"):
                                put(fn[:-4] + "_BOOT-INF", e, z.read(e))
                        cls = [e for e in z.namelist() if e.startswith("BOOT-INF/classes/") and not e.endswith("/")]
                        if cls:                              # the application's own classes (also classes its build generates, e.g. a Version class) as a plain jar
                            buf = io.BytesIO()
                            with zipfile.ZipFile(buf, "w") as zo:
                                for e in cls:
                                    zo.writestr(e[len("BOOT-INF/classes/"):], z.read(e))
                            put(fn[:-4] + "_BOOT-INF", "BOOT-INF-classes.jar", buf.getvalue())
                except zipfile.BadZipFile:
                    pass
            elif fn.endswith((".nar", ".war")):
                with zipfile.ZipFile(p) as z:
                    for e in z.namelist():
                        if e.endswith(".jar"):
                            put(fn, e, z.read(e))
    if skipped:
        log(f"{t}: dist_jars_to: {len(skipped)} unreadable jar(s) left out: {', '.join(skipped)}")
    return len(seen)


def arodnap_timings(rdir):
    """Time per section of one `arodnap repair` run, read from the tool's own out/manifest.json (Arodnap 0.1.0 writes analysis_runs + stage_timings, also when a run fails).
    No manifest (container killed, crash before the tool writes it): only the newest file under out/ tells how far the run got."""
    out = f"{rdir}/out"
    try:
        m = json.load(open(f"{out}/manifest.json"))
    except (OSError, ValueError):
        newest = None
        for dp, _, fs in os.walk(out):
            for f in fs:
                p = os.path.join(dp, f)
                mt = os.path.getmtime(p)
                if newest is None or mt > newest[0]:
                    newest = (mt, os.path.relpath(p, out))
        res = {"source": "none (no out/manifest.json: run killed or died before Arodnap wrote it)"}
        if newest:
            res["last_output"] = newest[1]
            res["last_output_at"] = datetime.datetime.fromtimestamp(newest[0], datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        return res
    sections = [{"section": "analysis:" + r.get("label", "?"), "started_at": r.get("started_at"), "completed_at": r.get("completed_at"),
                 "elapsed_s": round(r.get("elapsed_seconds") or 0, 1), "success": r.get("success")} for r in m.get("analysis_runs", [])]
    sections += [{"section": s.get("stage", "?"), "started_at": s.get("started_at"), "completed_at": s.get("completed_at"),
                  "elapsed_s": round(s.get("elapsed_seconds") or 0, 1), "success": s.get("success")} for s in m.get("stage_timings", [])]
    sections.sort(key=lambda s: s["started_at"] or "")
    rm = m.get("run_metadata") or {}
    res = {"source": "out/manifest.json", "tool_elapsed_s": round(rm.get("elapsed_seconds") or 0, 1), "sections": sections}
    failed = [s["section"] for s in sections if s["success"] is False]
    if failed:
        res["failed_section"] = failed[0]
    return res


def cmd_arodnap_timings(a):
    """Table of the section times of every `arodnap` run in results/ (from summary.json, or from out/manifest.json for runs made before summary.json carried them); --csv FILE also writes one row per section."""
    rows = []
    for sj in sorted(glob.glob(f"{ROOT}/results/*/arodnap_*/summary.json")):
        rdir = os.path.dirname(sj)
        run_name = os.path.basename(rdir)
        if run_name.startswith("arodnap_paper") or not os.path.isdir(f"{rdir}/out"):
            continue                                              # paper pipeline, or an evaluate result (tag arodnap): not a phase 1 run of Arodnap 0.1.0
        s = json.load(open(sj))
        if a.target and s.get("target") != resolve(a.target):
            continue
        tm = s.get("timings") or arodnap_timings(rdir)
        rows.append((s.get("target"), run_name, s.get("verdict") or ("exit 0" if s.get("exit") == 0 else f"exit {s.get('exit')}"), s.get("wall_s"), tm))
    for t, rn, v, wall, tm in rows:
        print(f"## {t}  {rn}  {v}  wall {wall} s")
        if not tm.get("sections"):
            print(f"   {tm['source']}" + (f"; last output {tm.get('last_output')} at {tm.get('last_output_at')}" if tm.get("last_output") else ""))
            continue
        for x in tm["sections"]:
            print(f"   {x['elapsed_s']:>10.1f} s  {x['section']:<34} {'' if x['success'] else 'FAILED'}")
    if a.csv:
        with open(a.csv, "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["target", "run", "verdict", "wall_s", "section", "started_at", "completed_at", "elapsed_s", "success"])
            for t, rn, v, wall, tm in rows:
                for x in tm.get("sections") or [{"section": "(no manifest)", "started_at": None, "completed_at": tm.get("last_output_at"), "elapsed_s": None, "success": None}]:
                    w.writerow([t, rn, v, wall, x["section"], x["started_at"], x["completed_at"], x["elapsed_s"], x["success"]])
        log(f"{len(rows)} run(s) written to {a.csv}")


MAVEN_CENTRAL = "https://repo1.maven.org/maven2"
SRC_ROOT_MARKS = ("/src/main/java/", "/src/java/", "/java/src/", "/src/")   # source root of a module, searched in this order in a leak file path


def maven_url(coord):
    g, art, v = coord.split(":")
    return f"{MAVEN_CENTRAL}/{g.replace('.', '/')}/{art}/{v}/{art}-{v}.jar"


def sha1_of(p):
    import hashlib
    h = hashlib.sha1()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def fetch_jar(spec):
    """Path of the jar of one module_build.fetch_jars entry {"maven": "group:artifact:version" (Maven Central) or "url": URL, "sha1": HEX}.
    Downloaded once into .cache/jars/<sha1>/ and checked against the sha1 of the recipe: jar files are never part of the repository."""
    import urllib.request
    url = spec.get("url") or maven_url(spec["maven"])
    d = f"{ROOT}/.cache/jars/{spec['sha1']}"
    p = f"{d}/{os.path.basename(url)}"
    if os.path.isfile(p) and sha1_of(p) == spec["sha1"]:
        return p
    os.makedirs(d, exist_ok=True)
    log(f"download {url}")
    urllib.request.urlretrieve(url, p + ".part")
    got = sha1_of(p + ".part")
    if got != spec["sha1"]:
        os.remove(p + ".part")
        raise SystemExit(f"{url}: sha1 {got}, recipe says {spec['sha1']}")
    os.replace(p + ".part", p)
    return p


def module_of(leak_file, t=None):
    """Module directory (its source root) of a leak file, e.g. core/src/main/java/a/B.java -> core/src/main/java: the file's directory minus the path of
    its `package` declaration (exact for any layout, e.g. Derby java/engine/); the SRC_ROOT_MARKS patterns only when the file cannot be read."""
    if t:
        try:
            src = open(f"{src_root_host(t)}/{leak_file}", encoding="utf-8", errors="replace").read()
            m = re.search(r"^\s*package\s+([\w.]+)\s*;", src, re.M)
            d = os.path.dirname(leak_file)
            pkg = m.group(1).replace(".", "/") if m else ""
            if not pkg:
                return d or "."
            if d == pkg:
                return "."
            if d.endswith("/" + pkg):
                return d[:-len(pkg) - 1]
        except OSError:
            pass
    for m in SRC_ROOT_MARKS:
        i = leak_file.find(m)
        if i >= 0:
            return leak_file[:i + len(m) - 1]
        if leak_file.startswith(m[1:]):
            return m[1:-1]
    raise SystemExit(f"no source root ({', '.join(SRC_ROOT_MARKS)}) in {leak_file}: give module_build.modules")


def nifi_front(t, owner, dj):
    """lib_dist/<nar>/ dirs in NiFi class-loader order for module_build.nifi_owner: jars outside nars first, then the Nar-Dependency-Id chain of the owner nar
    from the top ancestor down (nifi-jetty-bundle is the parent of a nar without a dependency), as sc_build.py nifi_order does for the evaluate build."""
    meta = {}
    for n in glob.glob(f"{ROOT}/pristine/{t}/**/*.nar", recursive=True):
        mf = zipfile.ZipFile(n).read("META-INF/MANIFEST.MF").decode("utf-8", "replace")
        d = {l.split(":", 1)[0].strip(): l.split(":", 1)[1].strip() for l in mf.splitlines() if ":" in l}
        meta[d.get("Nar-Id")] = (os.path.basename(n), d.get("Nar-Dependency-Id"))
    if owner not in meta:
        raise SystemExit(f"{t}: nifi_owner {owner} is not a Nar-Id of pristine/{t} (have: {', '.join(sorted(k for k in meta if k))})")
    chain, cur = [], owner
    while cur and cur not in chain:
        chain.append(cur)
        dep = meta.get(cur, (None, None))[1]
        cur = dep if dep else ("nifi-jetty-bundle" if cur != "nifi-jetty-bundle" else None)
    return [f"{dj}/*.jar"] + [f"{dj}/{meta[c][0]}/*.jar" for c in reversed(chain) if c in meta]


def stub_package_jar(path, packages):
    """Jar with one empty package-private interface per package (class file written directly, no javac: Arodnap would analyse a javac run).
    For an unused on-demand import of a package that has no classes left (javac 9+ rejects it; the javac of the original build did not)."""
    import struct, zipfile
    def utf8(x):
        b = x.encode()
        return b"\x01" + struct.pack(">H", len(b)) + b
    with zipfile.ZipFile(path, "w") as z:
        for pkg in packages:
            name = pkg.replace(".", "/") + "/ScPackageStub"
            cp = b"\x07\x00\x02" + utf8(name) + b"\x07\x00\x04" + utf8("java/lang/Object")
            cls = (b"\xca\xfe\xba\xbe" + struct.pack(">HHH", 0, 52, 5) + cp +
                   struct.pack(">HHHHHHH", 0x0600, 1, 3, 0, 0, 0, 0))   # interface abstract; this #1, super #3; no interfaces, fields, methods, attributes
            z.writestr(name + ".class", cls)


def module_build_sh(t, mb, dj):
    """build.sh for recipe arodnap.module_build: javac of the WHOLE module(s) of the leak files (no narrower scope), classpath in a fixed order:
    cp_front, lib_extra/ (fetch_jars), <dj>/*.jar, <dj>/<archive>/*.jar (jars of .nar / .war), cp_back, lib_stubs/sc_stubs.jar (stub_packages) last; a jar is listed once."""
    mods = mb.get("modules") or sorted({module_of(lf, t) for lf in recipe(t)["leak_files"]})
    front = list(mb.get("cp_front", [])) + (nifi_front(t, mb["nifi_owner"], dj) if mb.get("nifi_owner") else [])
    back = list(mb.get("cp_back", []))
    q = " ".join
    # language level: --release N (default 11; checks the API of N), or with "source": N  -source N -target N against the JDK's own classes, which javac_args such as
    # --add-exports java.base/sun.nio.ch=ALL-UNNAMED need (code that uses JDK internals; --release refuses those options)
    level = f"-source {int(mb['source'])} -target {int(mb['source'])}" if mb.get("source") else f"--release {int(mb.get('release', 11))}"
    # annotation processors: none, unless processor_path names jars (globs relative to the copy) whose processors the code needs, e.g. Lombok's generated getters
    proc = ("-processorpath \"$(ls " + q(mb["processor_path"]) + " | paste -sd:)\"") if mb.get("processor_path") else "-proc:none"
    return f"""#!/bin/bash
# Generated by sc.py from targets/{t}/recipe.json arodnap.module_build (do not edit here): javac of the whole module {q(mods)}.
set -e
cd "$(dirname "$0")"
rm -rf out_classes && mkdir -p out_classes
find {q(shlex.quote(m) for m in mods)} -name '*.java' > srcs.list
BACK=({q(back)})
CP=""
add() {{ for f in "$@"; do [ -f "$f" ] || continue; case ":$CP:" in *":$f:"*) continue;; esac; CP="${{CP:+$CP:}}$f"; done; }}
addnb() {{ for f in "$@"; do for b in "${{BACK[@]}}"; do [ "$f" = "$b" ] && continue 2; done; add "$f"; done; }}
add {q(front)}
add lib_extra/*.jar
addnb {dj}/*.jar
addnb {dj}/*/*.jar
add "${{BACK[@]}}"
add lib_stubs/sc_stubs.jar
echo "build.sh: $(wc -l < srcs.list) sources, $(echo "$CP" | tr ':' '\\n' | grep -c .) classpath jars"
javac {level} {q(shlex.quote(x) for x in mb.get('javac_args', []))} -nowarn -encoding UTF-8 {proc} -Xmaxerrs 5000 -d out_classes -cp "$CP" @srcs.list
"""


def arodnap_prepare_copy(t, proj, cfg=None):
    """Build inputs into the COPY of src/<t> (proj), from recipe.json arodnap (or cfg): extract, dist_jars_to, copy_files, module_build. Returns (cfg, default build command)."""
    cfg = cfg if cfg is not None else (recipe(t).get("arodnap") or {})   # per-target settings found while making the project build (JDK, extra build arguments)
    mb = cfg.get("module_build")
    ex = cfg.get("extract")                                      # files the stripped source copy lacks (e.g. dependency jars of a source-only dist), taken from the cached dist archive into the COPY
    if ex:
        os.makedirs(f"{proj}/{ex['to']}", exist_ok=True)
        run(["tar", "-xzf", f"{ROOT}/{ex['tar']}", "-C", f"{proj}/{ex['to']}", f"--strip-components={ex.get('strip', 0)}", "--wildcards", *([ex["members"]] if isinstance(ex["members"], str) else ex["members"])])
    dj = cfg.get("dist_jars_to") or ("lib_dist" if mb is not None else None)
    if dj:                                                       # every jar of the shipped distribution (pristine/<t>), also the jars inside .nar / .war archives, into this dir of the COPY: classpath of a build script that compiles one module with javac
        n = arodnap_dist_jars(t, f"{proj}/{dj}")
        log(f"{t}: {n} distribution jars in {dj}/ (jars of .nar / .war archives in a subdir per archive)")
    for cf in cfg.get("copy_files", []):                         # host files copied into the COPY's lib dir (e.g. ant.jar)
        os.makedirs(f"{proj}/{cf['to']}", exist_ok=True)
        run(["cp", cf["from"], f"{proj}/{cf['to']}/"])
    if mb is not None:                                           # module build (an empty {} is one too: no extra jars, default order): compile-only jars the distribution lacks (Maven Central, sha1-pinned) + generated build.sh
        os.makedirs(f"{proj}/lib_extra", exist_ok=True)
        for spec in mb.get("fetch_jars", []):
            shutil.copy2(fetch_jar(spec), f"{proj}/lib_extra/")
        if mb.get("stub_packages"):
            os.makedirs(f"{proj}/lib_stubs", exist_ok=True)
            stub_package_jar(f"{proj}/lib_stubs/sc_stubs.jar", mb["stub_packages"])
            log(f"{t}: module_build: stub classes for {', '.join(mb['stub_packages'])} in lib_stubs/sc_stubs.jar")
        with open(f"{proj}/build.sh", "w") as f:
            f.write(module_build_sh(t, mb, dj))
        os.chmod(f"{proj}/build.sh", 0o755)
        log(f"{t}: module_build: build.sh written, {len(mb.get('fetch_jars', []))} jar(s) in lib_extra/")
    return cfg, cfg.get("build_cmd") or ("./build.sh" if mb is not None else None)


def cmd_arodnap_input(a):
    """Make (and test) the Arodnap build input of a target whose project build cannot run: recipe.json arodnap.module_build = javac of the whole module(s)
    of the leak files against the distribution jars, plus pinned Maven Central jars the distribution lacks. Prints the key; --write puts it into recipe.json;
    --check builds it in the tool container exactly as `sc.py arodnap` would (missing packages are listed to choose --jar from)."""
    import urllib.request
    t = resolve(a.target)
    r = recipe(t)
    cur = r.get("arodnap") or {}
    if cur and "module_build" not in cur and not a.force:
        raise SystemExit(f"{t}: recipe.json arodnap is a project build ({', '.join(cur)}): --force to replace it by a module build")
    mb = dict(cur.get("module_build") or {})
    if a.module:
        mb["modules"] = a.module
    jars = list(mb.get("fetch_jars", []))
    for c in a.jar or []:
        sha = urllib.request.urlopen(maven_url(c) + ".sha1", timeout=30).read().decode().split()[0]
        spec = {"maven": c, "sha1": sha}
        fetch_jar(spec)                                          # downloaded and checked now, so a wrong coordinate fails here
        jars = [j for j in jars if j.get("maven") != c] + [spec]
    for u in a.jar_url or []:                                   # a jar outside Maven Central (e.g. Clojars): sha1 from the repository's <url>.sha1, checked on download
        sha = urllib.request.urlopen(u + ".sha1", timeout=30).read().decode().split()[0]
        spec = {"url": u, "sha1": sha}
        fetch_jar(spec)
        jars = [j for j in jars if j.get("url") != u] + [spec]
    for c in a.drop_jar or []:
        jars = [j for j in jars if j.get("maven") != c]
    if jars:
        mb["fetch_jars"] = jars
    else:
        mb.pop("fetch_jars", None)
    for key, val in (("cp_front", a.front), ("cp_back", a.back)):
        if val is not None:
            mb[key] = val
    if a.nifi_owner:
        mb["nifi_owner"] = a.nifi_owner
    if a.release:
        mb["release"] = a.release
        mb.pop("source", None)
    if a.source:
        mb["source"] = a.source
        mb.pop("release", None)
    if a.javac_arg is not None:
        mb["javac_args"] = a.javac_arg
    if a.stub_package is not None:
        mb["stub_packages"] = a.stub_package
    if a.processor_path is not None:
        mb["processor_path"] = a.processor_path
    new = {"jdk": str(a.jdk or cur.get("jdk", "17"))}
    new.update({k: v for k, v in cur.items() if k not in ("jdk", "module_build", "build_cmd", "dist_jars_to", "copy_files", "args")})
    new["module_build"] = mb
    mods = mb.get("modules") or sorted({module_of(lf, t) for lf in r["leak_files"]})
    print(json.dumps({"arodnap": new}, indent=2))
    print(f"modules compiled whole: {', '.join(mods)}")
    if a.write:
        r["arodnap"] = new
        with open(f"{ROOT}/targets/{t}/recipe.json", "w") as f:
            f.write(json.dumps(r, indent=2, ensure_ascii=False) + "\n")
        log(f"{t}: recipe.json arodnap written")
    if not a.check:
        return
    base = f"{ROOT}/arodnap_work/_check/{t}"
    proj = f"{base}/project"
    run(["rm", "-rf", base])
    os.makedirs(proj, exist_ok=True)
    run(["rsync", "-a", src_root_host(t) + "/", proj + "/"])
    arodnap_prepare_copy(t, proj, new)
    jdk = new["jdk"]
    inner = ("cd /w && bash /scenario/arodnap_prepare.sh && " if os.path.exists(f"{ROOT}/targets/{t}/arodnap_prepare.sh") else "cd /w && ") + "./build.sh"
    cmd = ["docker", "run", "--rm", "-e", f"JAVA_HOME=/usr/lib/jvm/java-{jdk}-openjdk-amd64", "-e", f"PATH=/usr/lib/jvm/java-{jdk}-openjdk-amd64/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
           "-v", f"{host_path(proj)}:/w", "-v", f"{host_path(ROOT + '/targets/' + t)}:/scenario:ro", TOOL_IMAGE, "bash", "-c", inner]
    log(f"{t}: build test of the module build (JDK {jdk}); log {base}/build.log")
    with open(f"{base}/build.log", "w") as lf:
        rc = subprocess.run(cmd, stdout=lf, stderr=subprocess.STDOUT).returncode
    out = open(f"{base}/build.log", errors="replace").read()
    nsrc = sum(1 for _ in open(f"{proj}/srcs.list")) if os.path.exists(f"{proj}/srcs.list") else 0
    if rc == 0:
        print(f"{t}: BUILD_OK, {nsrc} sources of {', '.join(mods)} compiled")
        return
    missing = {}
    for m in re.finditer(r"package (\S+) does not exist|class file for (\S+) not found", out):
        k = (m.group(1) or m.group(2)).rstrip(";")
        missing[k] = missing.get(k, 0) + 1
    nerr = re.search(r"^(\d+) errors?$", out, re.M)
    print(f"{t}: BUILD_FAILED (exit {rc}, {nerr.group(1) if nerr else '?'} errors, {nsrc} sources); see {base}/build.log")
    for k, c in sorted(missing.items(), key=lambda x: -x[1])[:25]:
        print(f"   missing {k}  ({c}x)")
    sys.exit(1)


def cmd_arodnap(a):
    """Phase 1 of a tool run (host side, NOT in the target container): copy of src/<t> -> `arodnap repair` in the tool container -> results/<t>/arodnap_<run>/ (patch, report, timing).
    Phase 2 is `evaluate --patch <that patch>`; with --evaluate both run in one go."""
    t = resolve(a.target)
    hold = (recipe(t).get("arodnap") or {}).get("hold")         # target the tool cannot be run on (reason recorded in recipe.json), e.g. sources no javac of JDK 17+ compiles
    if hold:
        raise SystemExit(f"{t}: Arodnap on hold: {hold}")
    root = src_root_host(t)
    home = arodnap_home()
    ext_env = []
    dist_label = ""
    if getattr(a, "ext", False):                                   # Arodnap 0.1.0 + MELT version extension (third_party/arodnap_ext: MELT_ext.diff): -source/-target instead of --release, extra javac options
        home = a.dist or EXT_HOME
        if a.dist:                                                 # trial distribution (e.g. same build with another Checker Framework): its directory name is part of the label and of the result name
            dist_label = os.path.basename(a.dist.rstrip("/"))
        if not os.path.exists(f"{home}/bin/arodnap"):
            raise SystemExit(f"{home}/bin/arodnap missing: run `bash third_party/arodnap_ext/build.sh` first (or set SC_ARODNAP_EXT_HOME)")
        ext_env = ["-e", "ARODNAP_SOURCE_TARGET=1"]
        # Heap 64 GiB for every JVM of the run (decision 2026-12-15; the WPI javac is a separate JVM that ARODNAP_OPTS does not reach, JAVA_TOOL_OPTIONS is read by all of them).
        # --xmx VALUE overrides it for a trial and adds "xmx<VALUE>" to the result name.
        ext_env += ["-e", f"JAVA_TOOL_OPTIONS=-Xmx{getattr(a, 'xmx', None) or DEFAULT_XMX}"]
        if getattr(a, "xmx", None):
            dist_label = (dist_label + "_" if dist_label else "") + "xmx" + a.xmx
        ac = recipe(t).get("arodnap") or {}
        jo = ac.get("javac_options") or " ".join((ac.get("module_build") or {}).get("javac_args", []))   # a module build's own javac options (--add-modules, --add-exports) are needed by the checker's javac runs too
        if jo:
            ext_env += ["-e", f"ARODNAP_JAVAC_OPTIONS={jo}"]
    if run(["docker", "image", "inspect", TOOL_IMAGE], check=False).returncode != 0:
        raise SystemExit(f"image {TOOL_IMAGE} missing: run `sc.py arodnap-image` first")
    cn = f"sc_arodnap_{t}"
    if run(["docker", "inspect", cn], check=False).returncode == 0:
        raise SystemExit(f"{cn} exists (a run of this target is active or died): `docker rm -f {cn}` after checking")
    name = f"arodnap_{'ext_' if ext_env else ''}{('dist_' + dist_label + '_') if dist_label else ''}{t}_{datetime.datetime.now():%Y%m%d_%H%M%S}"
    rdir = f"{ROOT}/results/{t}/{name}"
    proj = f"{ROOT}/arodnap_work/{t}/project"
    os.makedirs(f"{rdir}/out", exist_ok=True)
    os.makedirs(f"{ROOT}/.cache/m2", exist_ok=True)
    os.makedirs(f"{ROOT}/.cache/gradle", exist_ok=True)
    run(["rm", "-rf", f"{ROOT}/arodnap_work/{t}"])
    os.makedirs(proj, exist_ok=True)
    log(f"{t}: copy {root} to {proj}")
    run(["rsync", "-a", root + "/", proj + "/"])
    cfg, default_build = arodnap_prepare_copy(t, proj)
    jdk = a.jdk or str(cfg.get("jdk", "17"))
    extra = a.arodnap_args if a.arodnap_args is not None else cfg.get("args", "")
    build_cmd = a.build_cmd or default_build
    inner = f"/opt/arodnap/bin/arodnap repair /w --out-dir /out {extra}"
    if build_cmd:
        inner += " -- " + build_cmd
    prep = f"{ROOT}/targets/{t}/arodnap_prepare.sh"            # build fixes on the COPY (a flag or dependency the JDK 17 build needs); runs in /w before the tool, src/<t> is untouched
    if os.path.exists(prep):
        inner = "cd /w && bash /scenario/arodnap_prepare.sh && " + inner
    cmd = ["docker", "run", "--rm", "--name", cn, "--init", *(["--cpus", str(a.cpus)] if getattr(a, "cpus", None) else []), "-e", f"JAVA_HOME=/usr/lib/jvm/java-{jdk}-openjdk-amd64",
           "-e", f"PATH=/usr/lib/jvm/java-{jdk}-openjdk-amd64/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",   # the Checker Framework launcher starts a bare `javac` from PATH: without this it was the image's JDK 21 whatever JAVA_HOME said (found 2026-12-14, 82)
           *ext_env,
           "-v", f"{host_path(proj)}:/w", "-v", f"{host_path(rdir + '/out')}:/out", "-v", f"{host_path(home)}:/opt/arodnap:ro",
           "-v", f"{host_path(ROOT + '/.cache/m2')}:/root/.m2", "-v", f"{host_path(ROOT + '/.cache/gradle')}:/root/.gradle", "-v", f"{host_path(ROOT + '/targets/' + t)}:/scenario:ro", TOOL_IMAGE, "bash", "-c", inner]
    log(f"{t}: arodnap repair (JDK {jdk}); log {rdir}/arodnap.log")
    t0 = time.time()
    timed_out = False
    with open(f"{rdir}/arodnap.log", "w") as lf:
        try:
            r = subprocess.run(cmd, stdout=lf, stderr=subprocess.STDOUT, timeout=a.timeout or None)
        except subprocess.TimeoutExpired:                       # the docker client is killed, the container is not: remove it, record the run as a tool failure
            run(["docker", "rm", "-f", cn], check=False)
            timed_out = True
            r = subprocess.CompletedProcess(cmd, 124)
    wall = round(time.time() - t0, 1)
    patch = f"{rdir}/out/patches/arodnap.patch"
    rep = {}
    if os.path.exists(f"{rdir}/out/report.json"):
        rep = json.load(open(f"{rdir}/out/report.json"))
    touched = patch_files(patch) if os.path.exists(patch) else []
    leaks = recipe(t)["leak_files"]
    hit = [f for f in leaks if f in touched]
    summary = {"target": t, "tool": f"arodnap {ARODNAP_VERSION}" + (" + MELT ext" if ext_env else "") + (f" [dist {dist_label}]" if dist_label else ""), "jdk": jdk, "exit": r.returncode, "wall_s": wall, "patch": patch if touched else None,
               "patch_files": touched, "leak_files": leaks, "leak_files_patched": hit, "report_json": f"{rdir}/out/report.json" if rep else None}
    summary["timings"] = arodnap_timings(rdir)                   # time per section (analysis runs, stages) from Arodnap's out/manifest.json; `sc.py arodnap-timings` tabulates all runs
    summary["line"] = f"arodnap exit {r.returncode}, {wall} s, patch touches {len(touched)} file(s), leak file patched: {'yes' if hit else 'no'}"
    if summary["timings"].get("failed_section"):
        summary["line"] += f", failed in {summary['timings']['failed_section']}"
    if r.returncode != 0 or not touched:
        # tool failure is a RESULT (decision 2026-12-10): the build fixes of arodnap_prepare.sh / recipe.json are environment fixes, a failure inside the tool is recorded as it is
        why = ""
        try:
            why = " ".join(l.strip() for l in open(f"{rdir}/arodnap.log") if l.strip() and not l.startswith("Picked up JAVA_TOOL_OPTIONS"))[:300]   # that JVM notice is printed by every JVM of an --ext run and said nothing as the failure text
        except OSError:
            pass
        if timed_out:
            why = f"timeout: stopped after --timeout {a.timeout:g} s; " + why
            summary["timeout_s"] = a.timeout
        summary["verdict"] = "FAIL_TOOL" if r.returncode != 0 else "FAIL_NO_PATCH"
        summary["tool_failure"] = why
        summary["line"] = f"{summary['verdict']}: {summary['line']}; {why[:160]}"
    json.dump(summary, open(f"{rdir}/summary.json", "w"), indent=1)
    idx = f"{ROOT}/results/INDEX.md"
    with open(idx, "a") as f:
        f.write(f"| {datetime.date.today()} | {t} | `{name}` | {summary['line']} |\n")
    print(json.dumps(summary, indent=1))
    if r.returncode != 0 or not touched:
        sys.exit(1)
    if a.evaluate:
        a.patch, a.patched_dir, a.factor, a.max_triggers, a.tag, a.force = patch, None, None, None, a.tag or "arodnap", False   # fixed budget, the same as evaluate --patch
        cmd_evaluate(a)


def cmd_arodnap_paper_image(a):
    run(["docker", "build", "-f", f"{ROOT}/image/Dockerfile.arodnap_paper", "-t", PAPER_IMAGE, f"{ROOT}/image"], capture=False)


def make_patch(proj, orig_root, mp, out_path):
    """Unified diff (original source root -> tool result) of the files the paper pipeline really changed.
    The pipeline runs dos2unix on every source file, so git sees all CRLF files as changed: only files with a change that is not just a line ending are taken
    (git diff --ignore-cr-at-eol), their text is given the original line ending back, and the diff is made against the ORIGINAL file (applies with patch -p1 to src/<t>)."""
    names = run(["git", "-C", proj, "diff", "--ignore-cr-at-eol", "--name-only", "--", "src"], check=False).stdout.split()
    parts = []
    for n in names:
        o = mp.get(n)
        if not o:
            continue
        new = open(f"{proj}/{n}", "rb").read()
        old = open(f"{orig_root}/{o}", "rb").read()
        if b"\r\n" in old:
            new = new.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")
        tmp = f"{proj}/../_new.tmp"
        open(tmp, "wb").write(new)
        d = subprocess.run(["diff", "-u", "--label", f"a/{o}", "--label", f"b/{o}", f"{orig_root}/{o}", tmp], capture_output=True)
        os.remove(tmp)
        if d.returncode == 1:
            parts.append(d.stdout)
    data = b"".join(parts)
    open(out_path, "wb").write(data)
    return data.decode("utf-8", "replace")


def cmd_arodnap_paper(a):
    """PAPER version of Arodnap (python pipeline at commit 9a792b9, Java 11) on a normalized copy of the project; same two phases as `arodnap`.
    Normalization (lib/sc_paper_normalize.py) and the pipeline run in the tool container; the patch is the git diff of the normalized project mapped back to the original paths."""
    t = resolve(a.target)
    cfg = recipe(t).get("arodnap_paper")
    if not cfg:
        raise SystemExit(f"{t}: recipe.json has no key arodnap_paper (roots, libs): not configured yet")
    if run(["docker", "image", "inspect", PAPER_IMAGE], check=False).returncode != 0:
        raise SystemExit(f"image {PAPER_IMAGE} missing: run `sc.py arodnap-paper-image` first")
    for need in ("code/checker_framework/checker-framework-3.49.0/checker/dist/checker.jar", "code/arodnap/patch_materialization/RLPatcher-1.0-SNAPSHOT.jar", "code/rlfixer/enhanced/wala/classes"):
        if not os.path.exists(f"{PAPER_SRC}/{need}"):
            raise SystemExit(f"{PAPER_SRC}/{need} missing: `python3 -I {PAPER_SRC}/fetch_binaries.py /path/to/rlf-artifact.tar` (Zenodo 17211684)")
    cn = f"sc_arodnap_paper_{t}"
    if run(["docker", "inspect", cn], check=False).returncode == 0:
        raise SystemExit(f"{cn} exists (a run of this target is active or died): `docker rm -f {cn}` after checking")
    root = src_root_host(t)
    fix = getattr(a, "fix", None)
    jdk = str(getattr(a, "jdk", None) or "11")        # the paper tool targets Java 11; another value is a TRIAL outside the paper's conditions and is labelled in the result name
    name = f"arodnap_paper_{'jdk' + jdk + '_' if jdk != '11' else ''}{'fix' + fix + '_' if fix else ''}{t}_{datetime.datetime.now():%Y%m%d_%H%M%S}"
    rdir = f"{ROOT}/results/{t}/{name}"
    W = f"{ROOT}/arodnap_paper_work/{t}"
    run(["rm", "-rf", W])
    for d in (f"{W}/b", f"{W}/run", rdir):
        os.makedirs(d, exist_ok=True)
    tool_dir = PAPER_SRC
    if fix:
        # VARIANT, not the paper version: the artifact tree plus the files of one upstream commit (third_party/arodnap_paper_fix_<commit>/, see its FIX.txt)
        ov = f"{ROOT}/third_party/arodnap_paper_fix_{fix}"
        if not os.path.isdir(ov):
            raise SystemExit(f"unknown --fix {fix}: {ov} missing")
        jar = f"{ov}/code/restructure_plugins/prebuilt_plugin_jars/AutoCloseInjector-1.0-SNAPSHOT.jar"
        if not os.path.exists(jar):
            raise SystemExit(f"{jar} missing: restore it as described in {ov}/FIX.txt (checked against JARS.sha256)")
        tool_dir = f"{W}/tool"
        run(["cp", "-a", PAPER_SRC, tool_dir])
        run(["rsync", "-a", ov + "/code/", tool_dir + "/code/"])
    env = ["-e", f"JAVA_HOME=/usr/lib/jvm/java-{jdk}-openjdk-amd64", "-e", f"PATH=/usr/lib/jvm/java-{jdk}-openjdk-amd64/bin:/usr/bin:/bin"]
    if cfg.get("javac_options"):
        # environment fix for sources that use JDK-internal packages (the artifact does the same per benchmark in its Constants/RLCRunner `exports` table): javac reads JDK_JAVAC_OPTIONS
        env += ["-e", f"JDK_JAVAC_OPTIONS={cfg['javac_options']}"]
    libs = []
    for l in cfg.get("libs", []):
        libs += ["--lib", l if l.startswith("/") else "/pristine/" + l]
    extra_mounts = []
    if cfg.get("deps") == "maven":
        # compile-time jars that the shipped distribution does not contain (annotations, provided scope): the Maven classpath of the project, resolved on a copy with the
        # same build fixes as the Arodnap 0.1.0 run (targets/T/arodnap_prepare.sh, recipe key arodnap: jdk, --build-args)
        ac = recipe(t).get("arodnap") or {}
        margs = " ".join(shlex.quote(x) for x in re.findall(r"--build-args=(\S+)", ac.get("args", "")))
        os.makedirs(f"{W}/deps", exist_ok=True)
        dsrc = f"{W}/deps_src"
        run(["rsync", "-a", root + "/", dsrc + "/"])
        prep = f"{ROOT}/targets/{t}/arodnap_prepare.sh"
        pre = "bash /scenario/arodnap_prepare.sh && " if os.path.exists(prep) else ""
        inner = (f"cd /w && {pre}mvn -B -q -Dmaven.main.skip=true -Dmaven.test.skip=true -Dmaven.antrun.skip=true {margs} compile dependency:build-classpath -Dmdep.outputFile=target/cp.txt "
                 f"-DfailIfNoCompatibleModules=false ; find /w -path '*/target/cp.txt' | xargs cat | tr ':' '\\n' | grep '[.]jar$' | sort -u > /deps/jars.list; wc -l /deps/jars.list")
        os.makedirs(f"{ROOT}/.cache/m2", exist_ok=True)
        dcmd = ["docker", "run", "--rm", "-e", f"JAVA_HOME=/usr/lib/jvm/java-{ac.get('jdk', '17')}-openjdk-amd64", "-v", f"{host_path(dsrc)}:/w", "-v", f"{host_path(W + '/deps')}:/deps",
                "-v", f"{host_path(ROOT + '/.cache/m2')}:/root/.m2", "-v", f"{host_path(ROOT + '/targets/' + t)}:/scenario:ro", TOOL_IMAGE, "bash", "-c", inner]
        log(f"{t}: Maven classpath of the project (compile-time jars); log {rdir}/deps.log")
        with open(f"{rdir}/deps.log", "w") as lf:
            subprocess.run(dcmd, stdout=lf, stderr=subprocess.STDOUT)
        libs += ["--lib-list", "/deps/jars.list"]
        extra_mounts = ["-v", f"{host_path(W + '/deps')}:/deps:ro", "-v", f"{host_path(ROOT + '/.cache/m2')}:/root/.m2:ro"]
    ncmd = ["docker", "run", "--rm", "-v", f"{host_path(ROOT + '/lib')}:/sc:ro", "-v", f"{host_path(root)}:/orig:ro", "-v", f"{host_path(ROOT + '/pristine/' + t)}:/pristine:ro",
            "-v", f"{host_path(W + '/b')}:/b"] + extra_mounts + env + [PAPER_IMAGE, "python3", "/sc/sc_paper_normalize.py", "--src", "/orig", "--out", f"/b/{t}"]
    for r_ in cfg["roots"]:
        ncmd += ["--root", r_]
    if cfg.get("exclude_root_regex"):
        ncmd += ["--exclude-root-regex", cfg["exclude_root_regex"]]
    if cfg.get("exclude_lib_regex"):
        ncmd += ["--exclude-lib-regex", cfg["exclude_lib_regex"]]
    if cfg.get("release"):
        ncmd += ["--release", str(cfg["release"])]
    ncmd += libs
    log(f"{t}: normalize for the paper pipeline; log {rdir}/normalize.log")
    n0 = time.time()
    with open(f"{rdir}/normalize.log", "w") as lf:
        nr = subprocess.run(ncmd, stdout=lf, stderr=subprocess.STDOUT)
    leaks = recipe(t)["leak_files"]
    tool = f"arodnap paper version ({PAPER_COMMIT}), config bestconfig" + (f", VARIANT: + upstream commit {fix}" if fix else "")
    summary = {"target": t, "tool": tool + (f", TRIAL on JDK {jdk} (the paper tool targets Java 11)" if jdk != "11" else ""), "jdk": jdk, "leak_files": leaks}

    def finish(verdict, line, **kw):
        summary.update(kw)
        if verdict:
            summary["verdict"] = verdict
            line = f"{verdict}: {line}"
        summary["line"] = line
        json.dump(summary, open(f"{rdir}/summary.json", "w"), indent=1)
        with open(f"{ROOT}/results/INDEX.md", "a") as f:
            f.write(f"| {datetime.date.today()} | {t} | `{name}` | {line} |\n")
        print(json.dumps(summary, indent=1))

    if nr.returncode != 0:
        why = " ".join(l.strip() for l in open(f"{rdir}/normalize.log") if l.strip())[-300:]
        if cfg.get("version_mismatch") and jdk == "11":
            finish("VERSION_MISMATCH", f"paper tool targets Java 11, the project does not: {cfg['version_mismatch']} (not a tool result); {why[:120]}", exit=nr.returncode, patch=None, patch_files=[])
            sys.exit(1)
        finish("NOT_RUN_NORMALIZE", f"normalized project does not compile with JDK 11 / lib jars (not a tool result); {why[:200]}", exit=nr.returncode, patch=None, patch_files=[])
        sys.exit(1)
    mp = json.load(open(f"{W}/b/{t}.map.json"))
    if a.normalize_only:
        print(open(f"{rdir}/normalize.log").read().strip())
        return
    jar = "/opt/arodnap_paper/code/arodnap/patch_materialization/RLPatcher-1.0-SNAPSHOT.jar"
    inner = (f"cd /o && python3 /opt/arodnap_paper/code/arodnap/run_arodnap.py -b /b -r /o/tool_results/rlc -f /o/tool_results/rlfixer -p /o/tool_results/inference -c bestconfig > /o/paper.log 2>&1; rc=$?; "
             f"R=/o/tool_results/rlc/Best_Config; [ -f /o/tool_results/rlc/Best_Config_ReRun/{t}.txt ] && R=/o/tool_results/rlc/Best_Config_ReRun; "
             f"if [ $rc -eq 0 ]; then python3 /sc/sc_paper_bridge.py --rlc $R/{t}.txt --fixes /o/tool_results/rlfixer/Best_Config/fixes/{t}.txt --debug /o/tool_results/rlfixer/Best_Config/debug/{t}.txt "
             f"--jar {jar} --out /o/materialization > /o/bridge.log 2>&1; fi; exit $rc")
    pcmd = ["docker", "run", "--rm", "--name", cn, "--init", "-v", f"{host_path(tool_dir)}:/opt/arodnap_paper:ro", "-v", f"{host_path(ROOT + '/lib')}:/sc:ro", "-v", f"{host_path(W + '/b')}:/b",
            "-v", f"{host_path(W + '/run')}:/o", "-w", "/o"] + env + [PAPER_IMAGE, "bash", "-c", inner]
    log(f"{t}: paper pipeline (artifact code, bestconfig, JDK 11, no time limit); log {W}/run/paper.log")
    t0 = time.time()
    r = subprocess.run(pcmd, timeout=a.timeout or None)
    wall = round(time.time() - t0, 1)
    run(["cp", f"{W}/run/paper.log", f"{rdir}/arodnap.log"], check=False)
    run(["rsync", "-a", f"{W}/run/tool_results/", f"{rdir}/out/"], check=False)
    run(["rsync", "-a", f"{W}/run/materialization/", f"{rdir}/materialization/"], check=False)
    run(["cp", f"{W}/run/bridge.log", f"{rdir}/bridge.log"], check=False)
    try:
        mat = json.load(open(f"{rdir}/materialization/materialization.json"))
        summary["materialization"] = {k: v for k, v in mat.items() if k != "records"}
    except (OSError, ValueError):
        pass
    patch = f"{rdir}/arodnap_paper.patch"
    raw = make_patch(f"{W}/b/{t}", root, mp, patch)
    touched = patch_files(patch) if raw.strip() else []
    hit = [f for f in leaks if f in touched]
    base = f"paper pipeline exit {r.returncode}, {wall} s, patch touches {len(touched)} file(s), leak file patched: {'yes' if hit else 'no'}"
    why = ""
    if r.returncode != 0 or not touched:
        try:
            why = " ".join(l.strip() for l in open(f"{rdir}/arodnap.log") if l.strip())[-300:]
        except OSError:
            pass
    verdict = "FAIL_TOOL" if r.returncode != 0 else ("FAIL_NO_PATCH" if not touched else None)
    finish(verdict, base + (f"; {why[:160]}" if why else ""), exit=r.returncode, wall_s=wall, normalize_s=round(t0 - n0, 1), patch=patch if touched else None, patch_files=touched,
           leak_files_patched=hit, tool_failure=why or None)
    if verdict:
        sys.exit(1)
    if a.evaluate:
        a.patch, a.patched_dir, a.factor, a.max_triggers, a.tag, a.force = patch, None, None, None, a.tag or "arodnap_paper", False   # fixed budget, the same as evaluate --patch
        cmd_evaluate(a)


# ------------------------------------------------------------------ pipeline: baseline -> oracle -> (arodnap in parallel) -> evaluate, for many targets

PIPE_STEPS = ("baseline", "oracle", "arodnap", "evaluate")


def pipeline_select(a):
    """Targets of a pipeline run and the ones left out with the reason: no Arodnap input, arodnap.hold, not fetched, --exclude."""
    ts = [resolve(x) for x in a.targets] if a.targets else targets()
    excl = {resolve(x) for x in (a.exclude or [])}
    run_ts, out = [], {}
    for t in ts:
        ac = recipe(t).get("arodnap")
        if t in excl:
            out[t] = "--exclude"
        elif not ac:
            out[t] = "no Arodnap input (recipe.json has no arodnap key)"
        elif ac.get("hold"):
            out[t] = "arodnap.hold: " + ac["hold"][:110]
        elif not os.path.isdir(f"{ROOT}/pristine/{t}") or not os.path.isdir(f"{ROOT}/src/{t}"):
            out[t] = "not fetched (sc.py fetch)"
        else:
            run_ts.append(t)
    return run_ts, out


class PipelineState:
    """results/<t>/pipeline.json: status of each step of the last pipeline runs of a target (resume: finished steps are skipped)."""
    lock = threading.Lock()

    def __init__(self, t):
        self.t = t
        self.path = f"{ROOT}/results/{t}/pipeline.json"

    def load(self):
        try:
            return json.load(open(self.path))
        except (OSError, ValueError):
            return {"target": self.t, "steps": {}}

    def get(self, step):
        with PipelineState.lock:
            return self.load()["steps"].get(step) or {}

    def set(self, step, **kw):
        with PipelineState.lock:                                  # re-read under the lock: the target thread and the Arodnap thread of one target both write (an older copy overwrote steps)
            self.d = self.load()
            kw["at"] = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
            self.d["steps"][step] = kw
            os.makedirs(os.path.dirname(self.path), exist_ok=True)
            json.dump(self.d, open(self.path + ".tmp", "w"), indent=1)
            os.replace(self.path + ".tmp", self.path)


def reference_of(t):
    try:
        return json.load(open(f"{ROOT}/results/{t}/reference.json"))
    except (OSError, ValueError):
        return None


def newest_run_dir(t, prefix, since):
    """results/<t>/<prefix>* created by a step started at `since` (the step's own result)."""
    ds = [d for d in glob.glob(f"{ROOT}/results/{t}/{prefix}*") if os.path.isdir(d) and os.path.getmtime(d) >= since - 1]
    return max(ds, key=os.path.getmtime) if ds else None


def tail_text(path, n=25):
    try:
        with open(path, errors="replace") as f:
            return "".join(f.readlines()[-n:])[-3000:]
    except OSError:
        return ""


def collect_evidence(t, step, t0, dst, run_dir=None, step_log=None):
    """Copies the logs a failed step left into dst (logs/pipeline/<run>/<t>/<step>/): the step's own output, every file under logs/<t>/ written since
    the step started (boot log, exhaustion run, build logs), and the small text files of the result directory. Files over 4 MiB keep their last 4 MiB."""
    cap = 4 << 20
    def cp(src, rel):
        out = os.path.join(dst, rel)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        try:
            n = os.path.getsize(src)
            with open(src, "rb") as fi, open(out, "wb") as fo:
                if n > cap:
                    fi.seek(n - cap)
                    fo.write(f"[first {n - cap} bytes cut]\n".encode())
                fo.write(fi.read())
        except OSError:
            pass
    if step_log:
        cp(step_log, os.path.basename(step_log))
    lt = f"{ROOT}/logs/{t}"
    rn = os.path.basename(run_dir) if run_dir else None
    for dp, _, fs in os.walk(lt):
        rel = os.path.relpath(dp, lt).split(os.sep)
        if rn and len(rel) >= 2 and rel[0] in ("exhaust", "notes") and rel[1] != rn:
            continue                                             # another run's exhaustion (the oracle just before) is not this step's evidence
        for f in fs:
            fp = os.path.join(dp, f)
            try:
                if os.path.getmtime(fp) >= t0 - 1:
                    cp(fp, "logs_target/" + os.path.relpath(fp, lt))
            except OSError:
                pass
    if run_dir and os.path.isdir(run_dir):
        for sub in ("", "out"):
            for fp in glob.glob(os.path.join(run_dir, sub, "*")):
                if os.path.isfile(fp) and fp.rsplit(".", 1)[-1] in ("log", "json", "csv", "txt", "patch"):
                    cp(fp, "result/" + os.path.relpath(fp, run_dir))
    return dst


def cmd_pipeline(a):
    """baseline -> oracle -> evaluate of the Arodnap patch for every target that has an Arodnap input; Arodnap itself runs at the same time in its own pool.
    Target-side steps of one target run one after another (one container per target); -j targets at a time. Arodnap: --jobs-arodnap runs at a time (64 GiB heap each).
    Resumable: results/<t>/pipeline.json; a step that finished is not run again unless named in --redo (a new baseline makes oracle and evaluate stale)."""
    import concurrent.futures as cf
    run_ts, out = pipeline_select(a)
    steps = [s for s in PIPE_STEPS if not a.steps or s in a.steps]
    redo = set(a.redo or [])
    run_id = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    ldir = f"{ROOT}/logs/pipeline/{run_id}"
    print(f"pipeline {run_id}: {len(run_ts)} target(s), steps {', '.join(steps)}, -j {a.jobs}, arodnap jobs {a.jobs_arodnap}, arodnap timeout {a.arodnap_timeout:g} s; logs {ldir}")
    for t, why in out.items():
        print(f"  left out {t}: {why}")
    if a.dry_run:
        for t in run_ts:
            st, ref = PipelineState(t), reference_of(t)
            print(f"  {t}: reference {'real' if ref and ref.get('criterion') == REF_CRITERION else 'missing/old'}; " +
                  ", ".join(f"{s} {st.get(s).get('status', '-')}" for s in PIPE_STEPS))
        return
    os.makedirs(ldir, exist_ok=True)

    evlock = threading.Lock()
    running = {}

    def event(**kw):
        """logs/pipeline/<run>/events.jsonl: start and end of every step, with the steps running at that moment (shows the parallelism)."""
        with evlock:
            kw["ts"] = round(time.time(), 1)
            kw["at"] = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
            if kw["ev"] == "start":
                running[(kw["target"], kw["step"])] = kw["ts"]
            else:
                running.pop((kw["target"], kw["step"]), None)
            kw["running"] = sorted(f"{x}.{y}" for x, y in running)
            with open(f"{ldir}/events.jsonl", "a") as f:
                f.write(json.dumps(kw) + "\n")

    def sub(t, step, args):
        """Runs `sc.py <args>` for one step; returns (exit code, start time, wall seconds, log path). Output in logs/pipeline/<run>/<t>.<step>.log."""
        t0 = time.time()
        lp = f"{ldir}/{t}.{step}.log"
        event(ev="start", target=t, step=step, cmd=" ".join(args))
        with open(lp, "w") as lf:
            lf.write(f"# {datetime.datetime.now():%Y-%m-%d %H:%M:%S} sc.py {' '.join(args)}\n")
            lf.flush()
            r = subprocess.run([sys.executable, f"{ROOT}/sc.py"] + args, stdout=lf, stderr=subprocess.STDOUT)
            wall = round(time.time() - t0, 1)
            lf.write(f"# {datetime.datetime.now():%Y-%m-%d %H:%M:%S} exit {r.returncode} after {wall} s\n")
        event(ev="end", target=t, step=step, exit=r.returncode, wall_s=wall)
        log(f"pipeline {t}: {step} exit {r.returncode} ({wall:.0f} s)")
        return r.returncode, t0, wall, lp

    def timing(t0, wall):
        return {"started": datetime.datetime.fromtimestamp(t0).strftime("%Y-%m-%d %H:%M:%S"), "wall_s": wall}

    def evidence(t, step, ok, t0, lp, run_dir=None):
        """For a step that did not pass: last lines of its output and a copy of its logs, so the cause can be read without rerunning."""
        if ok:
            return {"log": lp}
        d = collect_evidence(t, step, t0, f"{ldir}/{t}/{step}", run_dir, lp)
        return {"log": lp, "evidence": d, "log_tail": tail_text(lp)}

    done = {t: {"target": False, "arodnap": "arodnap" not in steps} for t in run_ts}
    evq = threading.Lock()
    tex = cf.ThreadPoolExecutor(max_workers=a.jobs)
    aex = cf.ThreadPoolExecutor(max_workers=a.jobs_arodnap)
    futs = []

    def maybe_evaluate(t):
        with evq:
            if not (done[t]["target"] and done[t]["arodnap"]) or done[t].get("eval_queued"):
                return
            done[t]["eval_queued"] = True
        if "evaluate" in steps:
            futs.append(tex.submit(guard, t, "evaluate", step_evaluate, t))

    def guard(t, step, fn, *args):
        try:
            fn(*args)
        except Exception as e:                                   # one target's error never stops the others
            import traceback
            PipelineState(t).set(step, status="error", detail=f"{type(e).__name__}: {e}"[:300], traceback=traceback.format_exc()[-3000:])
            log(f"pipeline {t}: {step} raised {type(e).__name__}: {e}")
            if step in ("baseline", "oracle"):
                done[t]["target"] = True
                maybe_evaluate(t)

    def step_baseline_oracle(t):
        st = PipelineState(t)
        ref = reference_of(t)
        if "baseline" in steps:
            prevb = st.get("baseline")
            ran = "baseline" in redo or not ref or ref.get("criterion") != REF_CRITERION
            if ran:
                rc, t0, wall, lp = sub(t, "baseline", ["baseline", t])
                ref = reference_of(t)
            ok = bool(ref and ref.get("criterion") == REF_CRITERION and ref.get("control_verdict") == "PASS")
            if ran:
                fresh = bool(ref and ref.get("date") and ref["date"] >= datetime.datetime.fromtimestamp(t0).strftime("%Y-%m-%d %H:%M:%S"))
                ok = ok and fresh
                extra = dict(timing(t0, wall), exit=rc, **evidence(t, "baseline", ok, t0, lp))
            else:                                                # reference made before: keep the timing of the run that made it
                extra = {k: prevb[k] for k in ("started", "wall_s", "log", "exit") if k in prevb}
                extra["reused"] = True
            if ref:
                extra["parts_s"] = {"original_exhaust": (ref.get("original") or {}).get("seconds"), "rebuilt_compile": (ref.get("rebuilt") or {}).get("compile_s")}
            st.set("baseline", status="PASS" if ok else "FAIL", ref_date=(ref or {}).get("date"), **extra,
                   detail=(f"original EMFILE at {ref['original']['emfile_at_completed']}, rebuilt at {ref['rebuilt']['emfile_at_completed']}, budget {ref.get('budget_triggers')}"
                           if ref and ref.get("criterion") == REF_CRITERION else f"no reference under the {REF_CRITERION} rule (see {t}.baseline.log)"))
        ref = reference_of(t)
        ref_ok = bool(ref and ref.get("criterion") == REF_CRITERION and ref.get("control_verdict") == "PASS")
        if "oracle" in steps:
            prev = st.get("oracle")
            if not ref_ok:
                st.set("oracle", status="SKIPPED", detail="no passing reference")
            elif not os.path.exists(f"{ROOT}/targets/{t}/upstream_fix/fix.patch"):
                st.set("oracle", status="NO_FIX", detail="targets/<t>/upstream_fix/fix.patch missing")
            elif "oracle" in redo or prev.get("ref_date") != ref.get("date") or prev.get("status") in (None, "error"):
                tag = f"pl_oracle_{run_id}"
                rc, t0, wall, lp = sub(t, "oracle", ["oracle", t, "--tag", tag])
                d = newest_run_dir(t, f"{tag}_{t}_", t0)
                sm = json.load(open(f"{d}/summary.json")) if d and os.path.exists(f"{d}/summary.json") else {}
                v = sm.get("verdict") or f"NO_RESULT (exit {rc})"
                st.set("oracle", status=v, ref_date=ref.get("date"), run=os.path.basename(d) if d else None, exit=rc, **timing(t0, wall),
                       parts_s=run_parts(sm), detail=(sm.get("line") or "")[:200], **evidence(t, "oracle", v == "PASS", t0, lp, d))
        done[t]["target"] = True
        maybe_evaluate(t)

    def step_arodnap(t):
        st = PipelineState(t)
        prev = st.get("arodnap")
        if "arodnap" not in redo and prev.get("run") and os.path.isdir(f"{ROOT}/results/{t}/{prev['run']}"):
            log(f"pipeline {t}: arodnap done before ({prev['run']}, {prev.get('status')}), kept")
        else:
            args = ["arodnap", t, "--ext"] + (["--timeout", str(a.arodnap_timeout)] if a.arodnap_timeout else []) + (["--cpus", str(a.arodnap_cpus)] if a.arodnap_cpus else [])
            rc, t0, wall, lp = sub(t, "arodnap", args)
            d = newest_run_dir(t, f"arodnap_ext_{t}_", t0)
            s = json.load(open(f"{d}/summary.json")) if d and os.path.exists(f"{d}/summary.json") else {}
            v = s.get("verdict") or ("PATCH" if s.get("patch") else f"NO_RESULT (exit {rc})")
            tm = s.get("timings") or {}
            st.set("arodnap", status=v, run=os.path.basename(d) if d else None,
                   patch=s.get("patch"), leak_file_patched=bool(s.get("leak_files_patched")), exit=rc, **timing(t0, wall), tool_wall_s=s.get("wall_s"), limits={"timeout_s": a.arodnap_timeout or None, "xmx": DEFAULT_XMX, "cpus": a.arodnap_cpus},
                   parts_s={x["section"]: x["elapsed_s"] for x in tm.get("sections") or []}, failed_section=tm.get("failed_section"),
                   detail=(s.get("tool_failure") or "")[:200], **evidence(t, "arodnap", bool(s.get("patch")), t0, lp, d))
        done[t]["arodnap"] = True
        maybe_evaluate(t)

    def step_evaluate(t):
        st = PipelineState(t)
        ar, ref, orc = st.get("arodnap"), reference_of(t), st.get("oracle")
        if not ar.get("patch"):
            st.set("evaluate", status="SKIPPED", detail=f"no Arodnap patch ({ar.get('status')})")
            return
        if not (ref and ref.get("criterion") == REF_CRITERION and ref.get("control_verdict") == "PASS"):
            st.set("evaluate", status="SKIPPED", detail="no passing reference")
            return
        if a.require_oracle and orc.get("status") != "PASS":
            st.set("evaluate", status="SKIPPED", detail=f"oracle {orc.get('status')} (--require-oracle)")
            return
        prev = st.get("evaluate")
        if "evaluate" not in redo and prev.get("arodnap_run") == ar.get("run") and prev.get("ref_date") == ref.get("date") and prev.get("status") not in (None, "error"):
            log(f"pipeline {t}: evaluate done before ({prev.get('status')}), kept")
            return
        tag = f"pl_arodnap_{run_id}"
        rc, t0, wall, lp = sub(t, "evaluate", ["evaluate", t, "--patch", ar["patch"], "--tag", tag])
        d = newest_run_dir(t, f"{tag}_{t}_", t0)
        sm = json.load(open(f"{d}/summary.json")) if d and os.path.exists(f"{d}/summary.json") else {}
        v = sm.get("verdict") or f"NO_RESULT (exit {rc})"
        st.set("evaluate", status=v, arodnap_run=ar.get("run"), ref_date=ref.get("date"),
               run=os.path.basename(d) if d else None, oracle=orc.get("status"), exit=rc, **timing(t0, wall), parts_s=run_parts(sm),
               detail=(sm.get("line") or "")[:200], **evidence(t, "evaluate", v == "PASS", t0, lp, d))

    for t in run_ts:
        futs.append(tex.submit(guard, t, "baseline", step_baseline_oracle, t))
        if "arodnap" in steps:
            futs.append(aex.submit(guard, t, "arodnap", step_arodnap, t))
    while True:                                                  # evaluate jobs are added while others finish
        pending = [f for f in list(futs) if not f.done()]
        if not pending:
            break
        cf.wait(pending, return_when=cf.FIRST_COMPLETED)
    tex.shutdown()
    aex.shutdown()
    pipeline_report(run_ts, out, f"{ROOT}/results/pipeline_{run_id}", f"{ldir}/events.jsonl")


def run_parts(sm):
    """Parts of an evaluate / oracle run from its summary.json: build (compile), boot, exhaustion, total."""
    if not sm:
        return {}
    r = sm.get("result") or {}
    return {"build": sm.get("build_total_s"), "compile": sm.get("compile_s"), "boot": (r.get("boot") or {}).get("boot_seconds"),
            "exhaust": r.get("seconds"), "total": sm.get("evaluation_total_s")}


def pipeline_report(run_ts, out, base, events=None):
    """Table of the last pipeline state of every target: printed, and written as <base>.csv / <base>.md;
    <base>_timings.csv has one row per step and part (Arodnap sections, build / boot / exhaustion of oracle and evaluate)."""
    cols = ["target", "baseline", "baseline_s", "oracle", "oracle_s", "arodnap", "arodnap_s", "failed_section", "leak_file_patched", "evaluate", "evaluate_s", "note"]
    rows, trows = [], []
    for t in run_ts:
        st = PipelineState(t)
        g = st.get
        def w(s):
            x = g(s).get("wall_s")
            return f"{x:.0f}" + (" (earlier)" if g(s).get("reused") else "") if isinstance(x, (int, float)) else ""
        rows.append([t, g("baseline").get("status", "-"), w("baseline"), g("oracle").get("status", "-"), w("oracle"), g("arodnap").get("status", "-"), w("arodnap"),
                     g("arodnap").get("failed_section") or "", g("arodnap").get("leak_file_patched", ""), g("evaluate").get("status", "-"), w("evaluate"),
                     (g("evaluate").get("detail") or g("arodnap").get("detail") or g("baseline").get("detail") or "")[:120]])
        for s in PIPE_STEPS:
            x = g(s)
            if not x:
                continue
            trows.append([t, s, x.get("status"), "(step)", x.get("started"), x.get("wall_s"), x.get("evidence") or x.get("log") or ""])
            for k, v in (x.get("parts_s") or {}).items():
                trows.append([t, s, x.get("status"), k, "", v, ""])
    for t, why in out.items():
        rows.append([t, "-", "", "-", "", "-", "", "", "", "-", "", "left out: " + why[:110]])
    with open(base + "_timings.csv", "w", newline="") as f:
        cw = csv.writer(f)
        cw.writerow(["target", "step", "status", "part", "started", "seconds", "log_or_evidence"])
        cw.writerows(trows)
    if events and os.path.exists(events):
        evs = [json.loads(l) for l in open(events) if l.strip()]
        peak = max((len(e["running"]) for e in evs), default=0)   # "running" of an event includes the step it starts
        peak_a = max((sum(1 for r in e["running"] if r.endswith(".arodnap")) for e in evs), default=0)
        peak_t = max((sum(1 for r in e["running"] if not r.endswith(".arodnap")) for e in evs), default=0)
        print(f"parallelism: at most {peak} step(s) at once ({peak_t} target-side, {peak_a} Arodnap); events {events}")
    with open(base + ".csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(cols)
        w.writerows(rows)
    with open(base + ".md", "w") as f:
        f.write("| " + " | ".join(cols) + " |\n|" + "---|" * len(cols) + "\n")
        for r in rows:
            f.write("| " + " | ".join(str(x).replace("|", "/") for x in r) + " |\n")
    for r in rows:
        print(f"{r[0]:<15} baseline {r[1]:<5} {r[2]:>6}s  oracle {str(r[3]):<12} {r[4]:>5}s  arodnap {str(r[5]):<10} {r[6]:>6}s {str(r[7]):<20} evaluate {r[9]} {r[10]}s")
    log(f"pipeline report: {base}.md / .csv")


def cmd_pipeline_report(a):
    run_ts, out = pipeline_select(a)
    ev = sorted(glob.glob(f"{ROOT}/logs/pipeline/*/events.jsonl"))
    pipeline_report(run_ts, out, f"{ROOT}/results/pipeline_report_{datetime.datetime.now():%Y%m%d_%H%M%S}", ev[-1] if ev else None)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = ap.add_subparsers(dest="cmd", required=True)
    sp.add_parser("image").set_defaults(f=cmd_image)
    sp.add_parser("list").set_defaults(f=cmd_list)
    p = sp.add_parser("jdk-emfile", help="download, patch and build the EMFILE-note JDKs into tools/jdk-emfile/jdk/<v> (needed by baseline / evaluate)")
    p.add_argument("versions", nargs="*", help="11L 17L 21L 25L (default: the ones the targets use)")
    p.add_argument("--jobs", type=int, help="make jobs (default min(cpus, 96))")
    p.add_argument("--rebuild-image", action="store_true", help=f"rebuild {JDKBUILD_IMAGE} first")
    p.set_defaults(f=cmd_jdk_emfile)
    sp.add_parser("arodnap-paper-image", help=f"build the tool image {PAPER_IMAGE} (paper version of Arodnap, Java 11)").set_defaults(f=cmd_arodnap_paper_image)
    sp.add_parser("arodnap-image", help=f"build the tool image {TOOL_IMAGE} (Arodnap runs there, outside the target containers)").set_defaults(f=cmd_arodnap_image)
    for n, f in (("up", cmd_up), ("fetch", cmd_fetch), ("reset", cmd_reset), ("stop", cmd_stop), ("src-path", cmd_src_path)):
        p = sp.add_parser(n)
        p.add_argument("target")
        p.set_defaults(f=f)
    p = sp.add_parser("status")
    p.add_argument("target", nargs="?")
    p.set_defaults(f=cmd_status)
    p = sp.add_parser("rm")
    p.add_argument("target")
    p.add_argument("--yes", action="store_true")
    p.set_defaults(f=cmd_rm)
    p = sp.add_parser("build", help="compile + swap into /work (after reset)")
    p.add_argument("target")
    p.add_argument("--variant", choices=["rebuilt", "patched"], required=True)
    p.add_argument("--patched-dir")
    p.set_defaults(f=cmd_build)
    p = sp.add_parser("boot")
    p.add_argument("target")
    p.add_argument("--run")
    p.set_defaults(f=cmd_boot)
    p = sp.add_parser("exhaust", help="boot (unless --no-boot) and send leak triggers until EMFILE")
    p.add_argument("target")
    p.add_argument("--run")
    p.add_argument("--no-boot", action="store_true")
    p.add_argument("--max-triggers", type=int)
    p.add_argument("--sessions", type=int)
    p.add_argument("--max-seconds", type=float, default=0)
    p.add_argument("--no-stop-on-emfile", action="store_true")
    p.set_defaults(f=cmd_exhaust)
    p = sp.add_parser("baseline", help="reference: original jars reach EMFILE, rebuilt unpatched jars reproduce it")
    p.add_argument("target")
    p.add_argument("--max-triggers", type=int)
    p.add_argument("--sessions", type=int)
    p.set_defaults(f=cmd_baseline)
    p = sp.add_parser("evaluate", help="patched source -> compile -> swap -> exhaustion run -> verdict")
    p.add_argument("target")
    p.add_argument("--patched-dir")
    p.add_argument("--patch", help="unified diff against the source root (e.g. out/patches/arodnap.patch of `sc.py arodnap`); applied to a copy of src/<t> with `patch`")
    p.add_argument("--factor", type=float, default=None, help="override the fixed budget of the target (reference.json budget_triggers) by max(factor x triggers to EMFILE of the original run, original + 100)")
    p.add_argument("--max-triggers", type=int)
    p.add_argument("--tag")
    p.add_argument("--force", action="store_true")
    p.set_defaults(f=cmd_evaluate)
    p = sp.add_parser("arodnap", help="phase 1: run Arodnap (detector + patch generator) on a copy of src/<t> in the tool container; result in results/<t>/arodnap_<run>/")
    p.add_argument("target")
    p.add_argument("--jdk", choices=["11", "17", "21", "25"], help="JAVA_HOME of the tool container: runs Arodnap AND compiles the project (Arodnap needs 17+); default recipe.json arodnap.jdk, else 17")
    p.add_argument("--build-cmd", help="build command for the project (default recipe.json arodnap.build_cmd, else Arodnap detects Maven/Gradle/Ant), e.g. 'mvn -DskipTests compile'")
    p.add_argument("--arodnap-args", help="extra arguments of `arodnap repair`, e.g. '--analysis-timeout 3600 --field-transformations all'")
    p.add_argument("--timeout", type=float, default=0, help="wall clock limit of the whole tool run in seconds (0 = none); when hit, the container is removed and the run is FAIL_TOOL (timeout)")
    p.add_argument("--cpus", type=float, help="docker --cpus limit of the tool container (e.g. 16): keeps a GC-bound run from taking every core")
    p.add_argument("--evaluate", action="store_true", help="phase 2 right after: evaluate --patch (needs the baseline reference)")
    p.add_argument("--dist", help="with --ext: use this distribution directory instead of arodnap_ext/ (trial builds, e.g. another Checker Framework version in checker-framework/)")
    p.add_argument("--xmx", help="with --ext: trial value for JAVA_TOOL_OPTIONS=-Xmx<value> (all JVMs of the run); the default is " + DEFAULT_XMX + " (decision 2026-12-15)")
    p.add_argument("--ext", action="store_true", help="use the MELT version extension of Arodnap 0.1.0 (third_party/arodnap_ext, built by build.sh): -source/-target instead of --release; recipe arodnap.javac_options as extra javac options. Result is labelled 'arodnap 0.1.0 + MELT ext'")
    p.add_argument("--tag")
    p.set_defaults(f=cmd_arodnap)
    for name, fn, hlp in (("pipeline", cmd_pipeline, "baseline -> oracle -> evaluate of the Arodnap patch for many targets, Arodnap in parallel; resumable (results/<t>/pipeline.json)"),
                          ("pipeline-report", cmd_pipeline_report, "table of the last pipeline state of the targets (results/pipeline_report_<time>.md/.csv)")):
        p = sp.add_parser(name, help=hlp)
        p.add_argument("targets", nargs="*", help="targets (default: every target with an Arodnap input that is not on hold)")
        p.add_argument("--exclude", nargs="*", help="targets to leave out")
        p.set_defaults(f=fn)
        if name == "pipeline-report":
            continue
        p.add_argument("-j", "--jobs", type=int, default=4, help="targets whose target-side steps (baseline, oracle, evaluate) run at the same time (default 4)")
        p.add_argument("--jobs-arodnap", type=int, default=4, help="Arodnap runs at the same time, each with a 64 GiB heap (default 4)")
        p.add_argument("--arodnap-timeout", type=float, default=43200, help="wall clock limit of one Arodnap run in seconds (default 43200 = 12 h, decision 2026-12-24; 0 = none); a run that hits it is FAIL_TOOL (timeout)")
        p.add_argument("--arodnap-cpus", type=float, help="docker --cpus of each Arodnap container")
        p.add_argument("--steps", nargs="*", choices=PIPE_STEPS, help="only these steps (default all)")
        p.add_argument("--redo", nargs="*", choices=PIPE_STEPS, help="run these steps again even if they finished before")
        p.add_argument("--require-oracle", action="store_true", help="evaluate the Arodnap patch only when the oracle passed (default: evaluate anyway, the oracle verdict is reported next to it)")
        p.add_argument("--dry-run", action="store_true", help="print the targets, left-out targets and step states, run nothing")
    p = sp.add_parser("arodnap-input", help="make / test the Arodnap build input of a target without a runnable project build: recipe arodnap.module_build (javac of the whole module, pinned Maven Central jars)")
    p.add_argument("target")
    p.add_argument("--jar", action="append", metavar="G:A:V", help="compile-only jar from Maven Central (sha1 taken from Central, checked on download); repeatable")
    p.add_argument("--jar-url", action="append", metavar="URL", help="compile-only jar from another Maven repository (its URL.sha1 is used); repeatable")
    p.add_argument("--drop-jar", action="append", metavar="G:A:V", help="remove a jar from fetch_jars")
    p.add_argument("--module", action="append", help="module source root to compile whole (default: the one of each leak file); repeatable")
    p.add_argument("--front", nargs="*", help="classpath entries (globs relative to the copy) put first, e.g. lib_dist/guava-11.0.2.jar")
    p.add_argument("--back", nargs="*", help="classpath entries put last (e.g. shaded fat jars that carry old copies of other jars)")
    p.add_argument("--nifi-owner", help="Nar-Id whose class-loader chain goes first (NiFi targets)")
    p.add_argument("--jdk", choices=["17", "21", "25"], help="JDK of the tool container, runs Arodnap and the build (default: recipe arodnap.jdk, else 17)")
    p.add_argument("--release", type=int, help="javac --release (default 11)")
    p.add_argument("--source", type=int, help="javac -source/-target N instead of --release (needed with --javac-arg --add-exports for code using JDK internals)")
    p.add_argument("--javac-arg", action="append", help="extra javac argument, e.g. --add-exports=java.base/sun.nio.ch=ALL-UNNAMED; repeatable (replaces the list)")
    p.add_argument("--processor-path", action="append", help="annotation processor jar (glob relative to the copy, e.g. lib_dist/x_BOOT-INF/lombok-*.jar) instead of -proc:none; repeatable (replaces the list)")
    p.add_argument("--stub-package", action="append", help="package that gets an empty stub class on the classpath (for an unused on-demand import of a package with no classes); repeatable (replaces the list)")
    p.add_argument("--write", action="store_true", help="write the key into targets/<t>/recipe.json")
    p.add_argument("--check", action="store_true", help="build test in the tool container (arodnap_work/_check/<t>/)")
    p.add_argument("--force", action="store_true", help="replace an existing project-build arodnap key")
    p.set_defaults(f=cmd_arodnap_input)
    p = sp.add_parser("arodnap-timings", help="time per section (analysis runs, stages) of every `arodnap` run in results/, from Arodnap's out/manifest.json")
    p.add_argument("target", nargs="?", help="only this target (default: all)")
    p.add_argument("--csv", help="also write one row per section to this CSV file")
    p.set_defaults(f=cmd_arodnap_timings)
    p = sp.add_parser("arodnap-paper", help=f"phase 1 with the PAPER version of Arodnap (artifact code, bestconfig, Java 11, normalized project); result in results/<t>/arodnap_paper_<run>/")
    p.add_argument("target")
    p.add_argument("--timeout", type=float, default=0, help="wall clock limit of the pipeline run in seconds (0 = none)")
    p.add_argument("--normalize-only", action="store_true", help="only build and compile-check the normalized project (no tool run)")
    p.add_argument("--evaluate", action="store_true", help="phase 2 right after: evaluate --patch (needs the baseline reference)")
    p.add_argument("--tag")
    p.add_argument("--jdk", choices=["11", "17", "21"], default="11", help="TRIAL only: run the paper tool on another JDK (the paper targets Java 11); result name gets jdk<N>")
    p.add_argument("--fix", choices=["b71006e", "b71006e_5e1cdd0"], help="VARIANT (not the paper version): add the files of that upstream commit on top of the artifact, see third_party/arodnap_paper_fix_<commit>/FIX.txt")
    p.set_defaults(f=cmd_arodnap_paper)
    p = sp.add_parser("oracle", help="calibration: evaluate the upstream fix (targets/T/upstream_fix/fix.patch); expected verdict PASS")
    p.add_argument("target")
    p.add_argument("--tag")
    p.set_defaults(f=cmd_oracle)
    a = ap.parse_args()
    a.f(a)


if __name__ == "__main__":
    main()
