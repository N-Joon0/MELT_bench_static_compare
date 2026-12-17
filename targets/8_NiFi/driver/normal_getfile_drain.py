#!/usr/bin/env python3
"""8_NiFi normal trigger (search candidate): GetFile processor (Input Directory /work/gf_in, Keep Source File false, success auto-terminated, run schedule 200 ms) created and started on
first use (id in /work/run/proc_getfile.id). One trigger = drop one file into the input directory and wait until GetFile has consumed (read and deleted) it. Usage: normal_getfile_drain.py <unique>"""
import fcntl, json, os, sys, time, urllib.error, urllib.parse, urllib.request

C = "http://127.0.0.1:8080/nifi-api/controller/"
P = C + "process-groups/root/processors/"
cid = open("/work/run/client.id").read().strip()
idf = "/work/run/proc_getfile.id"
IN = "/work/gf_in"


def req(method, url, body=None, form=None):
    data, h = None, {"Accept": "application/json"}
    if body is not None:
        data, h["Content-Type"] = json.dumps(body).encode(), "application/json"
    if form is not None:
        data, h["Content-Type"] = urllib.parse.urlencode(form).encode(), "application/x-www-form-urlencoded"
    with urllib.request.urlopen(urllib.request.Request(url, method=method, data=data, headers=h), timeout=30) as r:
        return json.loads(r.read())


def ver():
    return req("GET", C + "revision")["revision"]["version"]


def with_rev(fn):
    """fn(version) does one REST call; a revision conflict (HTTP 409, concurrent sessions or a flow save in progress) is retried with a fresh revision."""
    for attempt in range(12):
        try:
            return fn(ver())
        except urllib.error.HTTPError as e:
            if e.code != 409 or attempt == 11:
                raise
            time.sleep(0.25)


os.makedirs(IN, exist_ok=True)
lock = open('/work/run/.normal_create.lock', 'w')
fcntl.flock(lock, fcntl.LOCK_EX)      # concurrent sessions: only the first one creates the processor
if not os.path.exists(idf):
    out = with_rev(lambda v: req("POST", P, form={"name": "getfile", "type": "org.apache.nifi.processors.standard.GetFile", "x": "500", "y": "100", "clientId": cid, "version": str(v)}))
    pid = out["processor"]["id"]
    with_rev(lambda v: req("PUT", P + pid, {"revision": {"clientId": cid, "version": v}, "processor": {"id": pid, "config": {"properties": {
        "Input Directory": IN, "Keep Source File": "false", "Polling Interval": "100 ms"}, "schedulingPeriod": "200 ms", "autoTerminatedRelationships": ["success"]}}}))
    with_rev(lambda v: req("PUT", P + pid, {"revision": {"clientId": cid, "version": v}, "processor": {"id": pid, "state": "RUNNING"}}))
    open(idf, "w").write(pid)
    time.sleep(1.0)
fcntl.flock(lock, fcntl.LOCK_UN)
u = sys.argv[1] if len(sys.argv) > 1 else "0"
f = f"{IN}/in_{u}_{int(time.time() * 1000)}.txt"
with open(f + ".tmp", "w") as fh:
    fh.write("normal trigger payload %s\n" % u)
os.rename(f + ".tmp", f)
for _ in range(300):          # up to 30 s: the first trigger after boot waits for the new processor (class loading) as well
    if not os.path.exists(f):
        sys.exit(0)
    time.sleep(0.1)
sys.exit(1)
