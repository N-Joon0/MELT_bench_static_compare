#!/usr/bin/env python3
"""Exhaustion run inside the target container: send leak triggers to the booted server until it hits EMFILE (nofile limit) or --max-triggers is reached.
Started by `sc.py exhaust` after boot.sh. Needs only python3 and the container's own JDK (no network, no docker CLI).

  python3 -I /sc/sc_exhaust.py --run NAME [--max-triggers N] [--sessions S] [--fd-limit 1024] [--no-stop-on-emfile] [--max-seconds T]

Trigger kinds (triggers.json "adapter"): http (urllib), exec (command run in this container), sidecar_java (a client JVM per session with the driver in /scenario/driver),
sidecar_py (a Python client module of /scenario/driver, one instance per session), file (file operations under /work or /logs).
Criterion (--criterion):
  real     (used by sc.py since 2026-12-22, user decision: the same EMFILE rule as MELT_bench tuned_leak) only a real EMFILE ends the run: a note of the
           patched JDK or an EMFILE line in a log. A measured server JVM must load the patched libjava (checked at start, exit 4 otherwise).
           fd >= fd_limit - slack is still recorded (fd_first_hit) but does not end the run. The onset is counted as in MELT_bench: triggers started
           (and completed) before the first EMFILE time (earliest note first_ns, else the time the log line was seen); emfile_first_done = triggers started before it.
  fd       (old rule, before 2026-12-22; still the default of this script so that pipelines started earlier keep their behaviour) the fd signal also ends the run.
Signals of EMFILE (all recorded, any one ends the run unless --no-stop-on-emfile):
  fd       the measured server process has >= fd_limit - slack open fds (ends the run only with criterion fd)
  log      "Too many open files" / EMFILE appears in a new line of a log file under /logs or /work
  note     the EMFILE-note file of a patched JDK (EMFILE_NOTE_FILE=/logs/notes/<run>/emfile_note.<pid>, optional) reports an event
  died     the server process disappeared during the run (recorded, not counted as EMFILE by itself)
           It ends the run, unless recipe run.ignore_server_died is true (targets whose trigger restarts the server: the process is missing for a few seconds at every trigger).
Leak warmup (recipe run.warmup_leak, default 0; --warmup-leak / --warmup-sleep override): before the measurement starts (t_start, first fd sample,
trigger count, per-trigger fds) send that many leak triggers one at a time, then sleep --warmup-sleep seconds (3). They are not counted in
triggers_completed, the fd growth or the onset; result.json "warmup" records them. A failed warmup trigger ends the run with error warmup_failed (exit 5).
Only 68_Derby_2 sets it (2026-12-28, the same condition as MELT_bench tuned_leak --warmup 1 and RQ2: a GC-reclaimable leak whose onset depends on
how far G1 grows the heap after start-up).
Output in /logs/exhaust/<run>/: result.json (summary), fd_series.csv (time, triggers completed, fds of each measured process), failures.log (first failed triggers).
Measured processes: command lines containing a scenario.json "process_match" string and (when recipe run.measure_cmdline_contains is set) that substring; command lines
containing run.exclude_cmdline_contains (client instances of the pristine distribution) or this script or SidecarRunner are never measured.
With scenario.json "process_match_regex": true (opt-in, 2027-01-01: 78_HBase_5, 85_Storm_4) the process_match strings are regular expressions (re.search), as in MELT_bench.
"""
import argparse
import csv
import glob
import hashlib
import importlib.util
import json
import os
import re
import select
import shlex
import statistics
import subprocess
import sys
import threading
import time
import types
import http.client
import urllib.error
import urllib.parse
import urllib.request

SC_DIR = os.path.dirname(os.path.abspath(__file__))
FD_SLACK = 3
EMFILE_RE = re.compile(rb"Too many open files|EMFILE")


# ------------------------------------------------------------------ process and fd measurement
def cmdlines():
    out = {}
    for p in os.listdir("/proc"):
        if p.isdigit():
            try:
                with open(f"/proc/{p}/cmdline", "rb") as f:
                    out[int(p)] = f.read().replace(b"\0", b" ").decode("utf-8", "replace").strip()
            except OSError:
                pass
    return out


def server_pids(sc, rec):
    pats = sc.get("process_match", [])
    pats = [pats] if isinstance(pats, str) else pats
    need = (rec.get("run") or {}).get("measure_cmdline_contains")
    excl = ["sc_exhaust.py", "SidecarRunner", "pgrep"] + list((rec.get("run") or {}).get("exclude_cmdline_contains") or [])
    me = os.getpid()
    hit = (lambda p, cl: re.search(p, cl) is not None) if sc.get("process_match_regex") else (lambda p, cl: p in cl)
    pids = []
    for pid, cl in cmdlines().items():
        if pid == me or not cl or any(e in cl for e in excl):
            continue
        if any(hit(p, cl) for p in pats) and (not need or need in cl):
            pids.append(pid)
    return sorted(pids)


def count_fds(pid):
    try:
        return len(os.listdir(f"/proc/{pid}/fd"))
    except OSError:
        return None


# ------------------------------------------------------------------ trigger adapters (run in this container)
class HttpAdapter:
    def __init__(self, trig, sc, ctx):
        self.sc, self.trig = sc, trig
        spec = trig.get("spec") or {}
        self.steps = spec.get("steps") or [trig]
        self.main = next((i for i, s in enumerate(self.steps) if s.get("main")), len(self.steps) - 1)
        self.base = f"http://127.0.0.1:{sc['port']}"
        self.timeout = float(trig.get("timeout_s", 30))
        self.min_interval = float(trig.get("min_interval_s", 0))
        self.last = 0.0
        # "keep_alive": true (opt-in per trigger, added 2026-12-22 for 14_Solr): one persistent HTTP/1.1 connection per session, like the MELT_bench sender.
        # Default (false): urllib, a new connection with `Connection: close` per request. Jetty 6 (Solr 3.5) leaves every such accepted socket to GC, so at 1 session
        # with a fast trigger the server held up to ~940 socket fds and reached EMFILE on sockets even with the leak fixed.
        self.keep_alive = bool(trig.get("keep_alive"))
        self.conn = None

    @staticmethod
    def res(v, unique):
        if isinstance(v, str):
            return v.replace("{unique}", str(unique))
        if isinstance(v, dict):
            return {k: HttpAdapter.res(x, unique) for k, x in v.items()}
        return v

    def one(self, step, unique):
        m = step["method"].upper()
        url = self.base + self.res(step.get("endpoint", ""), unique)
        params = self.res(dict(step.get("params", {})), unique)
        headers = self.res(dict(step.get("headers", {})), unique)
        data = None
        if m in ("GET", "HEAD", "DELETE") or step.get("query_params"):
            if params:
                url += ("&" if "?" in url else "?") + urllib.parse.urlencode(params)
        ctype = step.get("content_type")
        if "body" in step:
            data = self.res(step["body"], unique).encode()
            if ctype:
                headers.setdefault("Content-Type", ctype)
        elif m in ("POST", "PUT") and not step.get("query_params") and ctype and ctype.startswith("multipart/form-data"):
            # form fields; a value "@/path" is uploaded as a file part named after the path's basename
            boundary = "----scboundary%x" % int(time.time() * 1000000)
            out = []
            for k, v in params.items():
                if isinstance(v, str) and v.startswith("@"):
                    fp = v[1:]
                    with open(fp, "rb") as fh:
                        content = fh.read()
                    out.append(("--%s\r\nContent-Disposition: form-data; name=\"%s\"; filename=\"%s\"\r\nContent-Type: application/octet-stream\r\n\r\n"
                                % (boundary, k, os.path.basename(fp))).encode() + content + b"\r\n")
                else:
                    out.append(("--%s\r\nContent-Disposition: form-data; name=\"%s\"\r\n\r\n%s\r\n" % (boundary, k, v)).encode())
            out.append(("--%s--\r\n" % boundary).encode())
            data = b"".join(out)
            headers.setdefault("Content-Type", "multipart/form-data; boundary=" + boundary)
        elif m in ("POST", "PUT") and not step.get("query_params"):
            data = urllib.parse.urlencode(params).encode()
            headers.setdefault("Content-Type", "application/x-www-form-urlencoded")
        if self.keep_alive:
            return self.one_keep_alive(m, url, data, headers)
        req = urllib.request.Request(url, data=data, method=m, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as r:
                r.read()
                return r.status
        except urllib.error.HTTPError as e:
            e.read()
            return e.code

    def one_keep_alive(self, m, url, data, headers):
        path = url[len(self.base):] or "/"
        for attempt in (0, 1):                       # a connection the server closed in the meantime is opened again once
            if self.conn is None:
                self.conn = http.client.HTTPConnection("127.0.0.1", int(self.sc["port"]), timeout=self.timeout)
            try:
                self.conn.request(m, path, body=data, headers=headers)
                r = self.conn.getresponse()
                r.read()
                if (r.getheader("Connection") or "").lower() == "close":
                    self.conn.close()
                    self.conn = None
                return r.status
            except (http.client.HTTPException, ConnectionError, OSError):
                try:
                    self.conn.close()
                finally:
                    self.conn = None
                if attempt:
                    raise

    def send(self, unique):
        if self.min_interval:
            wait = self.last + self.min_interval - time.time()
            if wait > 0:
                time.sleep(wait)
            self.last = time.time()
        main = None
        for i, step in enumerate(self.steps):
            code = self.one(step, unique)
            if i == self.main:
                main = code
        return "ok" if main is not None and main < 400 else f"HTTP{main}"

    def close(self):
        if self.conn is not None:
            self.conn.close()
            self.conn = None


class ExecAdapter:
    def __init__(self, trig, sc, ctx):
        spec = trig["spec"]
        self.cmd, self.env, self.ok = spec["cmd"], spec.get("env") or {}, set(spec.get("ok_exit", [0]))
        self.timeout = float(trig.get("timeout_s", 60))
        self.ctx = ctx
        self.nerr = 0

    def fmt(self, s, unique):
        vals = {"unique": unique, "session": self.ctx["session"], "name": self.ctx["name"], "port": self.ctx["port"], "host": "127.0.0.1"}
        return re.sub(r"\{(unique|session|name|port|host)\}", lambda m: str(vals[m.group(1)]), str(s))

    def send(self, unique):
        env = dict(os.environ, **{k: self.fmt(v, unique) for k, v in self.env.items()})
        cmd = ["timeout", "-k", "5", str(int(self.timeout))] + [self.fmt(a, unique) for a in self.cmd]
        r = subprocess.run(cmd, capture_output=True, text=True, env=env)
        if r.returncode in (124, 137):
            return "Timeout"
        if r.returncode not in self.ok:
            return f"Exit{r.returncode}: " + (r.stdout + " | " + r.stderr)[-200:].replace("\n", " ")
        return "ok"

    def close(self):
        pass


class SidecarJavaAdapter:
    """A client JVM (lib/java/SidecarRunner + the driver of /scenario/driver) per session; one stdin line per trigger, one reply line per trigger."""

    def __init__(self, trig, sc, ctx):
        self.spec = trig["spec"]
        self.sc, self.ctx = sc, ctx
        self.timeout = float(trig.get("timeout_s", 60))
        self.proc = None
        self.buf = b""
        self.errfile = None
        self.cmd = self._command()

    def _command(self):
        jdk = os.environ.get("JDK_HOME", "/usr/lib/jvm/java-11-openjdk-amd64")
        jars = []
        for g in self.spec.get("cp", []):
            g = "/work/" + g[len("base/"):] if g.startswith("base/") else g
            jars += sorted(glob.glob(g))
        if self.spec.get("cp") and not jars:
            raise RuntimeError(f"no client jars match {self.spec['cp']} (run sc.py fetch and sc.py reset)")
        srcs = [f"{SC_DIR}/java/Driver.java", f"{SC_DIR}/java/SidecarRunner.java"] + sorted(glob.glob("/scenario/driver/*.java"))
        h = hashlib.sha256()
        for s in srcs:
            h.update(open(s, "rb").read())
        h.update(("".join(f"{os.path.basename(j)}:{os.path.getsize(j)};" for j in jars)).encode())
        out = f"/tmp/sc_sidecar/{h.hexdigest()[:16]}"
        if not os.path.exists(f"{out}/.done"):
            os.makedirs(out, exist_ok=True)
            r = subprocess.run([f"{jdk}/bin/javac", "-nowarn", "-d", out, "-cp", ":".join(jars)] + srcs, capture_output=True, text=True)
            if r.returncode:
                raise RuntimeError("javac of the sidecar failed: " + (r.stdout + r.stderr)[-1500:])
            open(f"{out}/.done", "w").close()
        env_args = list(self.spec.get("jvm_args", ["-Xmx256m", "-XX:ActiveProcessorCount=2"]))
        return [f"{jdk}/bin/java"] + env_args + ["-cp", ":".join([out] + jars), "SidecarRunner", self.spec["driver"], "127.0.0.1", str(self.sc["port"])] + [str(x) for x in self.spec.get("args", [])]

    def _readline(self, timeout):
        end = time.monotonic() + timeout
        fd = self.proc.stdout.fileno()
        while b"\n" not in self.buf:
            left = end - time.monotonic()
            if left <= 0 or not select.select([fd], [], [], left)[0]:
                return None
            chunk = os.read(fd, 65536)
            if not chunk:
                rest, self.buf = self.buf, b""
                return rest
            self.buf += chunk
        line, self.buf = self.buf.split(b"\n", 1)
        return line

    def _kill(self):
        p, self.proc = self.proc, None
        if p is not None:
            try:
                p.kill()
                p.wait(10)
            except Exception:
                pass

    def _start(self):
        import tempfile
        env = {k: v for k, v in os.environ.items() if k not in ("EMFILE_NOTE_FILE", "JAVA_TOOL_OPTIONS")}
        self.errfile = tempfile.TemporaryFile()
        self.buf = b""
        self.proc = subprocess.Popen(self.cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.errfile, env=env, bufsize=0)
        line = self._readline(float(self.spec.get("init_timeout_s", 120)))
        if line is None or line.strip() != b"READY":
            msg = (line or b"timeout").decode("utf-8", "replace").strip()
            self.errfile.seek(0)
            tail = self.errfile.read()[-300:].decode("utf-8", "replace").replace("\n", " | ")
            self._kill()
            raise RuntimeError(f"sidecar init failed: {msg} {tail}")

    def send(self, unique):
        if self.proc is None or self.proc.poll() is not None:
            self._kill()
            self._start()
        try:
            self.proc.stdin.write((str(unique) + "\n").encode())
        except Exception:
            self._kill()
            return "SidecarDied"
        line = self._readline(self.timeout)
        if line is None:
            self._kill()
            return "Timeout"
        parts = line.decode("utf-8", "replace").split("\t")
        if parts[0] == "ok":
            return "ok"
        if not line:
            self._kill()
            return "SidecarDied"
        return "err: " + " ".join(parts[3:] or parts)[:200]

    def close(self):
        if self.proc is not None:
            try:
                self.proc.stdin.close()
                self.proc.wait(15)
            except Exception:
                self._kill()
            self.proc = None


class SidecarPyAdapter:
    """The trigger is sent by a Python client of the target (/scenario/<spec.module>, class Client), kept alive for the session. Port of MELT_bench
    scripts/gen/adapters/sidecar_py.py: the client gets the same ctx attributes and its send() returns {"status": ..., "nbytes": ...} or {"exc": ...}, so the
    driver modules of MELT_bench are used unchanged. The module is loaded into this process (python3 -I: standard library only, no sibling imports)."""

    def __init__(self, trig, sc, ctx):
        spec = trig.get("spec") or {}
        rel = spec.get("module")
        if not rel:
            raise ValueError("sidecar_py needs spec.module")
        mspec = importlib.util.spec_from_file_location(f"sidecar_{os.path.basename(rel)[:-3]}_{ctx['session']}", os.path.join("/scenario", rel))
        mod = importlib.util.module_from_spec(mspec)
        mspec.loader.exec_module(mod)
        self.client = mod.Client(types.SimpleNamespace(spec=spec, trigger=trig, host="127.0.0.1", port=int(ctx["port"]), timeout=float(trig.get("timeout_s", 30)),
                                                       session=ctx["session"], name=ctx["name"], role="base", target_dir="/scenario"))
        if hasattr(self.client, "setup"):
            self.client.setup()

    def send(self, unique):
        r = self.client.send(unique)
        if not isinstance(r, dict):
            return "ok" if r else "HTTP500"
        if r.get("exc"):
            return f"exc {r['exc']}"
        status = int(r.get("status", 500))
        return "ok" if status < 400 else f"HTTP{status}"

    def close(self):
        if hasattr(self.client, "teardown"):
            self.client.teardown()


class FileAdapter:
    """One trigger = file operations in a watched directory. Port of MELT_bench scripts/gen/adapters/file.py: spec {"root": "work" | "logs", "dir": ..., "ops": [write | append |
    rename | delete]}; root work = /work, logs = /logs of this container. min_interval_s of the trigger = least time between two starts in a session, as for http."""

    def __init__(self, trig, sc, ctx):
        self.spec, self.ctx = trig.get("spec") or {}, ctx
        if not self.spec.get("ops") or not self.spec.get("dir"):
            raise ValueError("file needs spec.dir and spec.ops")
        roots = {"work": "/work", "logs": "/logs"}
        root = self.spec.get("root", "work")
        if root not in roots:
            raise ValueError(f"file adapter: unknown root {root!r}")
        self.dir = os.path.normpath(f"{roots[root]}/{self.spec['dir']}")
        if not (self.dir + "/").startswith(roots[root] + "/"):
            raise ValueError("file adapter: dir leaves the root")
        self.min_interval = float(trig.get("min_interval_s", 0))
        self.last = 0.0
        os.makedirs(self.dir, exist_ok=True)

    def fmt(self, s, unique):
        vals = {"unique": unique, "session": self.ctx["session"], "role": "base"}
        return re.sub(r"\{(unique|session|role)\}", lambda m: str(vals[m.group(1)]), str(s))

    def send(self, unique):
        if self.min_interval:
            wait = self.last + self.min_interval - time.time()
            if wait > 0:
                time.sleep(wait)
            self.last = time.time()
        for op in self.spec["ops"]:
            path, kind = f"{self.dir}/{self.fmt(op['name'], unique)}", op["op"]
            if kind == "write":                                  # written under a temporary name, then renamed: the watcher never sees half a file
                n = int(op.get("bytes", 1024))
                seed = self.fmt(op.get("text", "{unique}\n"), unique) or "x"
                with open(f"{path}.tmp", "wb") as f:
                    f.write((seed * (n // len(seed) + 1))[:n].encode())
                os.chmod(f"{path}.tmp", 0o644)
                os.replace(f"{path}.tmp", path)
            elif kind == "append":
                with open(path, "a") as f:
                    f.write(self.fmt(op.get("text", "{unique}\n"), unique))
            elif kind == "rename":
                os.replace(path, f"{self.dir}/{self.fmt(op['to'], unique)}")
            elif kind == "delete":
                os.remove(path)
            else:
                raise ValueError(f"unknown file op {kind!r}")
        return "ok"

    def close(self):
        pass


ADAPTERS = {"http": HttpAdapter, "exec": ExecAdapter, "sidecar_java": SidecarJavaAdapter, "sidecar_py": SidecarPyAdapter, "file": FileAdapter}


# ------------------------------------------------------------------ logs
class LogWatcher:
    """Finds new "Too many open files" lines in log-like files under /logs and /work (offsets are taken at the start: old lines never count).

    Files are tracked by inode, not by path (2026-12-24). A rolling appender renames system.log to system.log.1 during a run; with path keys the renamed file looked
    new and was read from byte 0, so EMFILE lines of an EARLIER run in the same /logs counted (59_Cassandra_4 oracle, 2026-12-24: false log-only EMFILE). Now the
    renamed file keeps its read offset. When an inode shows up under another path, its first bytes must match the head seen before; otherwise the inode number was
    reused by a new file, which is read from the start. A file that shrank was truncated (copytruncate) and is read again from the start."""

    HEAD = 256

    def __init__(self, run_dir):
        self.state = {}          # (st_dev, st_ino) -> {"off": bytes read, "head": first bytes, "path": last path}
        self.hits = []
        self.skip = run_dir
        self.last_list = 0.0
        self.files = []
        self.scan(initial=True)

    def list_files(self):
        if time.time() - self.last_list < 10:
            return self.files
        self.last_list = time.time()
        files = []
        for root in ("/logs", "/work"):
            for dp, dn, fn in os.walk(root):
                if dp.startswith(self.skip):
                    dn[:] = []
                    continue
                dn[:] = [d for d in dn if d not in ("lib", "jdk", "docs", "webapps", "node_modules", "ext", "site")]
                for n in fn:
                    if n.endswith((".log", ".out", ".err", ".txt", ".trace")) or ".log." in n:
                        files.append(f"{dp}/{n}")
        self.files = files
        return files

    def _head(self, p):
        try:
            with open(p, "rb") as f:
                return f.read(self.HEAD)
        except OSError:
            return None

    def scan(self, initial=False):
        for p in self.list_files():
            try:
                st = os.stat(p)
            except OSError:
                continue
            key, size = (st.st_dev, st.st_ino), st.st_size
            s = self.state.get(key)
            if s is not None and s["path"] != p:                 # renamed (log rolling) or a reused inode number
                head = self._head(p)
                if head is None:
                    continue
                if head[:len(s["head"])] != s["head"]:
                    s = None
            if s is None:
                head = self._head(p)
                if head is None:
                    continue
                s = self.state[key] = {"off": size if initial else 0, "head": head, "path": p}
            s["path"] = p
            if len(s["head"]) < self.HEAD and size > len(s["head"]):   # the file was shorter than HEAD when first seen
                s["head"] = self._head(p) or s["head"]
            if size < s["off"]:                                   # truncated in place: what is there now is new
                s["off"] = 0
            if size <= s["off"]:
                continue
            try:
                with open(p, "rb") as f:
                    f.seek(s["off"])
                    data = f.read(min(size - s["off"], 8 << 20))
            except OSError:
                continue
            s["off"] += len(data)
            m = EMFILE_RE.search(data)
            if m and not initial:
                self.hits.append({"file": p, "t": time.time(), "line": data[max(0, m.start() - 80):m.end() + 80].decode("utf-8", "replace").replace("\n", " ")})


def read_notes(run, detail=False):
    """Total EMFILE notes of the run (every JVM started with EMFILE_NOTE_FILE); with detail: (total, earliest first_ns, {pid: total})."""
    tot, first, by_pid = 0, None, {}
    try:
        sys.path.insert(0, SC_DIR)
        from sc_emfile_note import read   # noqa: E402
        for p in glob.glob(f"/logs/notes/{run}/emfile_note.*"):
            r = read(p)
            if r and r["total"]:
                tot += r["total"]
                by_pid[str(r["pid"])] = r["total"]
                if r["first_ns"] and (first is None or r["first_ns"] < first):
                    first = r["first_ns"]
    except Exception:
        pass
    return (tot, first, by_pid) if detail else tot


def libjava_of(pid):
    """Path of the libjava.so a JVM has loaded (from /proc/<pid>/maps), None if not found."""
    try:
        with open(f"/proc/{pid}/maps") as f:
            for line in f:
                if line.rstrip().endswith("/libjava.so"):
                    return line.split(None, 5)[-1].strip()
    except OSError:
        pass
    return None


def libjava_patched(path):
    try:
        with open(path, "rb") as f:
            return b"EMFILE_NOTE_FILE" in f.read()
    except OSError:
        return False


# ------------------------------------------------------------------ main
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--run", required=True)
    ap.add_argument("--max-triggers", type=int)
    ap.add_argument("--sessions", type=int)
    ap.add_argument("--fd-limit", type=int, default=1024)
    ap.add_argument("--no-stop-on-emfile", action="store_true")
    ap.add_argument("--criterion", choices=("fd", "real"), default="fd", help="real: only a real EMFILE (JDK note or log line) ends the run (sc.py since 2026-12-22)")
    ap.add_argument("--max-seconds", type=float, default=0)
    ap.add_argument("--sample-interval", type=float, default=0.25)
    ap.add_argument("--settle", type=float, default=5.0, help="seconds to keep sampling after the last trigger")
    ap.add_argument("--warmup-leak", type=int, help="leak triggers sent before the measurement (default: recipe run.warmup_leak, else 0)")
    ap.add_argument("--warmup-sleep", type=float, default=3.0, help="seconds between the warmup and the measurement")
    a = ap.parse_args()
    rec = json.load(open("/scenario/recipe.json"))
    sc = json.load(open("/scenario/scenario.json"))
    trig = next(t for t in json.load(open("/scenario/triggers.json"))["triggers"] if t.get("group", "leak") == "leak")
    run = rec.get("run") or {}
    sessions = a.sessions or run.get("sessions", 1)
    max_trig = a.max_triggers or run.get("max_triggers", 1000)
    run_dir = f"/logs/exhaust/{a.run}"
    os.makedirs(run_dir, exist_ok=True)
    pids0 = server_pids(sc, rec)
    if not pids0:
        print("no server process found (boot first)", file=sys.stderr)
        sys.exit(3)
    real = a.criterion == "real"
    jvm_check = {}
    if real:
        for p in pids0:
            lj, via = libjava_of(p), "maps"
            if not lj:          # /proc/<pid>/maps unreadable (server runs as another user, no SYS_PTRACE: 24_CrateDB): the JDK of the java binary on the command line
                argv0 = (cmdlines().get(p) or "").split(" ")[0]
                if argv0.endswith("/bin/java"):
                    lj, via = os.path.realpath(os.path.dirname(os.path.dirname(argv0)) + "/lib/libjava.so"), "cmdline"
            jvm_check[str(p)] = {"libjava": lj, "via": via, "patched": bool(lj) and libjava_patched(lj)}
        if not os.environ.get("EMFILE_NOTE_FILE") or not any(v["patched"] for v in jvm_check.values()):
            msg = f"criterion real: EMFILE_NOTE_FILE={os.environ.get('EMFILE_NOTE_FILE')!r}; no measured server JVM with the patched libjava (EMFILE note): {jvm_check}"
            print(msg, file=sys.stderr)
            json.dump({"run": a.run, "error": "stock_jdk", "message": msg, "jvm_check": jvm_check}, open(f"{run_dir}/result.json", "w"), indent=1)
            sys.exit(4)
    n_warm = a.warmup_leak if a.warmup_leak is not None else int(run.get("warmup_leak") or 0)
    warmup = None
    if n_warm > 0:          # leak warmup, before anything of the measurement (MELT_bench tuned_leak --warmup: one at a time, then sleep 3 s)
        warmup = {"triggers": n_warm, "sleep_s": a.warmup_sleep, "results": []}
        try:
            wad = ADAPTERS[trig["adapter"]](trig, sc, {"session": 0, "name": rec["name"], "port": sc["port"]})
        except Exception as e:
            wad, warmup["results"] = None, [{"res": f"setup: {str(e)[:150]}"}]
        for i in range(1, n_warm + 1) if wad else ():
            t0 = time.time()
            try:
                res = wad.send(f"w{i}")
            except Exception as e:
                res = f"exc {type(e).__name__}: {str(e)[:150]}"
            warmup["results"].append({"res": res, "start": round(t0, 3), "seconds": round(time.time() - t0, 3)})
            print(f"warmup trigger {i}/{n_warm}: {res}", flush=True)
            if res != "ok":
                break
        if wad:
            try:
                wad.close()
            except Exception:
                pass
        if len(warmup["results"]) < n_warm or any(r["res"] != "ok" for r in warmup["results"]):
            msg = f"leak warmup failed: {warmup['results']}"
            print(msg, file=sys.stderr)
            json.dump({"run": a.run, "error": "warmup_failed", "message": msg, "warmup": warmup}, open(f"{run_dir}/result.json", "w"), indent=1)
            sys.exit(5)
        time.sleep(a.warmup_sleep)
        warmup["measure_start"] = round(time.time(), 3)
    starts, dones = [], []    # time_ns of every trigger start / completion: onset count against the first EMFILE time, as MELT_bench tuned_leak
    watcher = LogWatcher(run_dir)
    state = {"sent": 0, "done": 0, "ok": 0, "fail": 0, "kinds": {}, "stop": False, "signal": None, "signal_at": None, "pids": list(pids0), "first_hit": None}
    per_trigger = []          # (triggers completed, fds of the busiest measured process) read right after every trigger: exact, unlike the 1 s samples
    lock = threading.Lock()
    fail_log = open(f"{run_dir}/failures.log", "w")
    t_start = time.time()

    def worker(session):
        ctx = {"session": session, "name": rec["name"], "port": sc["port"]}
        try:
            ad = ADAPTERS[trig["adapter"]](trig, sc, ctx)
        except Exception as e:
            with lock:
                state["kinds"]["setup: " + str(e)[:150]] = state["kinds"].get("setup: " + str(e)[:150], 0) + 1
                state["stop"] = True
            return
        while True:
            with lock:
                if state["stop"] or state["sent"] >= max_trig:
                    break
                state["sent"] += 1
                n = state["sent"]
                starts.append(time.time_ns())
            try:
                res = ad.send(str(n))
            except Exception as e:
                res = f"exc {type(e).__name__}: {str(e)[:150]}"
            peak = max((c for c in (count_fds(p) for p in state["pids"]) if c is not None), default=None)
            with lock:
                dones.append(time.time_ns())
                state["done"] += 1
                if peak is not None:
                    per_trigger.append((state["done"], peak))
                    if peak >= a.fd_limit - FD_SLACK and state["first_hit"] is None:
                        state["first_hit"] = {"done": state["done"], "sent": state["sent"], "t": round(time.time() - t_start, 3), "fd": peak}
                        if not a.no_stop_on_emfile and not real:
                            state["stop"] = True
                if res == "ok":
                    state["ok"] += 1
                else:
                    state["fail"] += 1
                    k = res.split(":")[0][:40]
                    state["kinds"][k] = state["kinds"].get(k, 0) + 1
                    if state["fail"] <= 30:
                        fail_log.write(f"{time.time():.3f} trigger {n} session {session}: {res}\n")
                        fail_log.flush()
        try:
            ad.close()
        except Exception:
            pass

    threads = [threading.Thread(target=worker, args=(s,), daemon=True) for s in range(sessions)]
    series = []
    died = False
    max_fd = 0
    for t in threads:
        t.start()
    settle_until = None
    while True:
        time.sleep(a.sample_interval)
        pids = server_pids(sc, rec)
        if pids:
            state["pids"] = pids
        fds = {p: count_fds(p) for p in pids}
        fds = {p: v for p, v in fds.items() if v is not None}
        total = sum(fds.values())
        with lock:
            done = state["done"]
        series.append((round(time.time() - t_start, 2), done, total, dict(fds)))
        max_fd = max(max_fd, max(fds.values()) if fds else 0)
        watcher.scan()
        note_total = read_notes(a.run)
        sig = None
        if fds and max(fds.values()) >= a.fd_limit - FD_SLACK and not real:
            sig = "fd"
        if watcher.hits:
            sig = "log" if sig is None else sig + "+log"
        if note_total:
            sig = "note" if sig is None else sig + "+note"
        if not pids:
            died = True
        if sig and state["signal"] is None:
            with lock:
                state["signal"], state["signal_at"] = sig, {"t": round(time.time() - t_start, 2), "sent": state["sent"], "done": state["done"]}
            print(f"EMFILE signal {sig} after {state['done']} completed triggers ({time.time() - t_start:.1f} s)", flush=True)
            if not a.no_stop_on_emfile:
                with lock:
                    state["stop"] = True
        if died and not a.no_stop_on_emfile and not (rec.get("run") or {}).get("ignore_server_died"):
            with lock:
                state["stop"] = True
        alive_workers = any(t.is_alive() for t in threads)
        if not alive_workers:
            if settle_until is None:
                settle_until = time.time() + a.settle
            elif time.time() >= settle_until:
                break
        if a.max_seconds and time.time() - t_start > a.max_seconds:
            with lock:
                state["stop"] = True
    fail_log.close()
    # server state at the end
    end_pids = server_pids(sc, rec)
    end_fd = sum(c for c in (count_fds(p) for p in end_pids) if c is not None)
    # fd growth per trigger: least squares over the completed-trigger axis, skipping the first few triggers (start-up work)
    skip = min(10, max(1, state["done"] // 10))
    pts = [(d, f) for d, f in per_trigger if d >= skip and f < a.fd_limit - FD_SLACK]
    slope = None
    if len(pts) >= 5 and len({d for d, _ in pts}) >= 3:
        xs, ys = [p[0] for p in pts], [p[1] for p in pts]
        mx, my = statistics.fmean(xs), statistics.fmean(ys)
        den = sum((x - mx) ** 2 for x in xs)
        slope = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / den if den else None
    first_fd = series[0][2] if series else None
    if real:
        note_total, note_first_ns, note_by_pid = read_notes(a.run, detail=True)
        log_ns = int(watcher.hits[0]["t"] * 1e9) if watcher.hits else None
        first_ns, src = (note_first_ns, "jdk_note") if note_first_ns else (log_ns, "log") if log_ns else (None, None)
        if first_ns and log_ns and log_ns < first_ns:
            first_ns, src = log_ns, "log"
        started_before = sum(1 for t in starts if t < first_ns) if first_ns else None
        completed_before = sum(1 for t in dones if t < first_ns) if first_ns else None
        emfile = {"emfile_reached": first_ns is not None, "emfile_signal": state["signal"], "emfile_at": state["signal_at"],
                  "emfile_first_done": started_before, "triggers_started_before_first_emfile": started_before,
                  "triggers_completed_before_first_emfile": completed_before, "onset_source": src,
                  "first_emfile_s": round(first_ns / 1e9 - t_start, 3) if first_ns else None, "note_by_pid": note_by_pid, "jvm_check": jvm_check}
    else:
        emfile = {"emfile_reached": state["signal"] is not None or state["first_hit"] is not None, "emfile_signal": state["signal"] or ("fd" if state["first_hit"] else None),
                  "emfile_at": state["signal_at"], "emfile_first_done": (state["first_hit"] or {}).get("done") or (state["signal_at"] or {}).get("done")}
    result = {
        "run": a.run, "criterion": a.criterion, "target": rec["name"], "adapter": trig["adapter"], "sessions": sessions, "max_triggers": max_trig, "fd_limit": a.fd_limit,
        "triggers_sent": state["sent"], "triggers_completed": state["done"], "triggers_ok": state["ok"], "triggers_failed": state["fail"], "failure_kinds": state["kinds"],
        **emfile, "fd_first_hit": state["first_hit"],
        "log_hits": watcher.hits[:3], "note_events": read_notes(a.run),
        "server_died": died, "server_alive_at_end": bool(end_pids),
        "fd_first_sample": first_fd, "fd_max_single_process": max_fd, "fd_end_total": end_fd,
        "fd_growth_per_trigger": round(slope, 3) if slope is not None else None,
        "seconds": round(time.time() - t_start, 1), "measured_pids": pids0, "cmdline_of_first_pid": cmdlines().get(pids0[0], "")[:200],
    }
    if warmup:
        result["warmup"] = warmup
    json.dump(result, open(f"{run_dir}/result.json", "w"), indent=1)
    with open(f"{run_dir}/fd_series.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["t_s", "triggers_completed", "fd_total", "fd_by_pid"])
        for t, d, tot, by in series:
            w.writerow([t, d, tot, json.dumps(by)])
    print(json.dumps({k: result[k] for k in ("triggers_completed", "triggers_failed", "emfile_reached", "emfile_signal", "emfile_first_done", "server_died", "fd_growth_per_trigger", "seconds")}), flush=True)


if __name__ == "__main__":
    main()
