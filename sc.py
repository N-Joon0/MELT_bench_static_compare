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
Single steps: up, reset, build, boot, exhaust, stop, status, rm, src-path, list.
Target = number (6), name (Jena) or directory name (6_Jena).
"""
import argparse
import datetime
import json
import math
import os
import re
import shlex
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.abspath(__file__))
IMAGE = "sc-runtime:1"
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
    return sorted(os.listdir(f"{ROOT}/targets"), key=lambda n: int(n.split("_", 1)[0]))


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


def emfile_jdk_root():
    return os.environ.get("SC_EMFILE_JDK_ROOT")


# ------------------------------------------------------------------ commands
def cmd_image(a):
    run(["docker", "build", "-t", IMAGE, f"{ROOT}/image"], capture=False)


def cmd_list(a):
    for t in targets():
        r = recipe(t)
        res = f"{ROOT}/results/{t}/reference.json"
        ref = json.load(open(res)) if os.path.exists(res) else None
        print(f"{t:<14} jdk {r['jdk']:<3} {r['resource_class']:<10} container {container_state(t) or '-':<8} "
              f"{'reference: EMFILE at ' + str(ref['original']['emfile_at_completed']) + ' triggers (' + ref['control_verdict'] + ')' if ref else 'no reference yet'}")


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


def build(t, variant, patched_dir=None):
    """compile + swap; returns the build result dict. Raises SystemExit(2) semantics through the return code."""
    if variant == "patched":
        if not patched_dir or not os.path.isdir(patched_dir):
            raise SystemExit("--patched-dir DIR (an existing directory) is required")
        dx(t, ["bash", "-c", "rm -rf /build/patched && mkdir -p /build"])
        run(["docker", "cp", os.path.abspath(patched_dir) + "/.", f"{cname(t)}:/build/patched"])
    cmd = ["python3", "-I", "/sc/sc_build.py", "--variant", variant] + (["--patched-dir", "/build/patched"] if variant == "patched" else [])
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
    log(f"{t}: boot exit {code}, healthy {ok}, {info['boot_seconds']} s")
    return info


def cmd_boot(a):
    t = resolve(a.target)
    info = boot(t, a.run or "boot")
    print(json.dumps(info, indent=1))
    sys.exit(0 if info["healthy"] else 1)


def exhaust(t, run_name, max_triggers=None, sessions=None, no_stop=False, max_seconds=0):
    cmd = ["python3", "-I", "/sc/sc_exhaust.py", "--run", run_name, "--fd-limit", str(FD_LIMIT)]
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
    info = boot(t, name)
    if not info["healthy"]:
        return {"boot_failed": True, "boot": info}, b, {"build_s": round(tb, 1)}, name
    res = exhaust(t, name, max_triggers, sessions)
    res["boot"] = info
    return res, b, {"build_s": round(tb, 1), "total_s": round(time.time() - t0, 1)}, name


def at(res):
    """Triggers completed when EMFILE was seen (None when it was not)."""
    return res.get("emfile_first_done") if res and res.get("emfile_reached") else None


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
    ok = n_reb is not None and abs(n_reb - n_orig) <= max(0.25 * n_orig, 30)
    verdict = "PASS" if ok else "FAIL"
    ref = {"target": t, "date": str(datetime.datetime.now()), "original": {"run": n1, "emfile_at_completed": n_orig, "fd_growth_per_trigger": r1.get("fd_growth_per_trigger"),
           "seconds": r1.get("seconds")}, "rebuilt": {"run": n2, "emfile_at_completed": n_reb, "fd_growth_per_trigger": (r2 or {}).get("fd_growth_per_trigger"),
           "compile_s": (b2 or {}).get("compile_s"), "build_status": (b2 or {}).get("status")}, "control_verdict": verdict, "sessions": r1.get("sessions"), "max_triggers_used": r1.get("max_triggers")}
    os.makedirs(os.path.dirname(ref_path), exist_ok=True)
    json.dump(ref, open(ref_path, "w"), indent=1)
    log(f"{t}: control {verdict}: original EMFILE at {n_orig}, rebuilt at {n_reb}")
    sys.exit(0 if ok else 1)


def cmd_evaluate(a):
    t = resolve(a.target)
    ref_path = f"{ROOT}/results/{t}/reference.json"
    if not os.path.exists(ref_path):
        raise SystemExit(f"{t}: no reference: run `sc.py baseline {t}` first")
    ref = json.load(open(ref_path))
    if ref["control_verdict"] != "PASS" and not a.force:
        raise SystemExit(f"{t}: the rebuild control did not pass; results of patched runs would mean nothing (use --force to run anyway)")
    n_ref = ref["original"]["emfile_at_completed"]
    budget = a.max_triggers or max(math.ceil(a.factor * n_ref), n_ref + 100)     # at least 100 triggers beyond the reference EMFILE point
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
    elif res.get("server_died"):
        verdict = "FAIL_SERVER_DIED"
    elif res["triggers_completed"] < budget * 0.95:
        verdict = "INCONCLUSIVE_FEW_TRIGGERS"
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
    summary["line"] = f"{verdict}: growth {grow} vs {grow_ref}, {res.get('triggers_completed')} of {budget} triggers"
    save_run(t, name, dict(summary, result=res, build=b))
    print(json.dumps(summary, indent=1))
    sys.exit(0 if verdict == "PASS" else 1)


def oracle_tree(t):
    """Builds results/<t>/_oracle_tree/ = the files touched by targets/<t>/upstream_fix/fix.patch, copied from the pristine source and patched (host `patch`)."""
    pf = f"{ROOT}/targets/{t}/upstream_fix/fix.patch"
    if not os.path.exists(pf):
        raise SystemExit(f"{t}: no upstream fix patch (targets/{t}/upstream_fix/fix.patch)")
    root = src_root_host(t)
    tree = f"{ROOT}/results/{t}/_oracle_tree"
    run(["rm", "-rf", tree])
    files = re.findall(r"(?m)^diff --git a/(\S+)", open(pf).read())
    for f in files:
        os.makedirs(os.path.dirname(f"{tree}/{f}"), exist_ok=True)
        if os.path.exists(f"{root}/{f}"):                       # a file the fix adds does not exist in the old source
            run(["cp", f"{root}/{f}", f"{tree}/{f}"])
    run(["patch", "-p1", "-d", tree, "-i", pf])
    return tree


def cmd_oracle(a):
    """Calibration: evaluate the upstream fix of the target. A correct fix must give PASS; anything else points to the tester (or a fix that does not apply)."""
    t = resolve(a.target)
    a.patched_dir = oracle_tree(t)
    a.tag = a.tag or "oracle"
    a.factor, a.max_triggers, a.force = 1.5, None, False
    cmd_evaluate(a)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = ap.add_subparsers(dest="cmd", required=True)
    sp.add_parser("image").set_defaults(f=cmd_image)
    sp.add_parser("list").set_defaults(f=cmd_list)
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
    p.add_argument("--patched-dir", required=True)
    p.add_argument("--factor", type=float, default=1.5, help="trigger budget = max(factor x triggers to EMFILE of the reference, reference + 100); default factor 1.5")
    p.add_argument("--max-triggers", type=int)
    p.add_argument("--tag")
    p.add_argument("--force", action="store_true")
    p.set_defaults(f=cmd_evaluate)
    p = sp.add_parser("oracle", help="calibration: evaluate the upstream fix (targets/T/upstream_fix/fix.patch); expected verdict PASS")
    p.add_argument("target")
    p.add_argument("--tag")
    p.set_defaults(f=cmd_oracle)
    a = ap.parse_args()
    a.f(a)


if __name__ == "__main__":
    main()
