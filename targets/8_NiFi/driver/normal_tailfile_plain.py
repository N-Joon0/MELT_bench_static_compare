#!/usr/bin/env python3
"""8_NiFi normal trigger (search candidate): a SECOND TailFile processor on /work/tl/plain.log WITHOUT a Rolling Filename Pattern (the leak needs the pattern: the DirectoryStream of
getRolledOffFiles is only opened with it). Created on first use (id in /work/run/proc_plain.id), then started for <seconds>, appended one line and stopped.
Usage: normal_tailfile_plain.py <seconds_running>"""
import fcntl, json, os, sys, time, urllib.error, urllib.parse, urllib.request

C = "http://127.0.0.1:8080/nifi-api/controller/"
P = C + "process-groups/root/processors/"
cid = open("/work/run/client.id").read().strip()
idf = "/work/run/proc_plain.id"


def req(method, url, body=None, form=None):
    data = None if body is None else json.dumps(body).encode()
    h = {"Accept": "application/json"}
    if body is not None:
        h["Content-Type"] = "application/json"
    if form is not None:
        data = urllib.parse.urlencode(form).encode()
        h["Content-Type"] = "application/x-www-form-urlencoded"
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


lock = open('/work/run/.normal_create.lock', 'w')
fcntl.flock(lock, fcntl.LOCK_EX)      # concurrent sessions: only the first one creates the processor
if not os.path.exists(idf):
    open("/work/tl/plain.log", "a").write("line 1\n")
    out = with_rev(lambda v: req("POST", P, form={"name": "tailplain", "type": "org.apache.nifi.processors.standard.TailFile", "x": "300", "y": "100", "clientId": cid, "version": str(v)}))
    pid = out["processor"]["id"]
    with_rev(lambda v: req("PUT", P + pid, {"revision": {"clientId": cid, "version": v}, "processor": {"id": pid, "config": {"properties": {
        "File to Tail": "/work/tl/plain.log", "State File": "/work/state/tail_plain.state", "Initial Start Position": "Beginning of File"},
        "schedulingPeriod": "1 sec", "autoTerminatedRelationships": ["success"]}}}))
    open(idf, "w").write(pid)
fcntl.flock(lock, fcntl.LOCK_UN)
pid = open(idf).read().strip()
open("/work/tl/plain.log", "a").write("more %f\n" % time.time())
for state in ("RUNNING", "STOPPED"):
    out = with_rev(lambda v: req("PUT", P + pid, {"revision": {"clientId": cid, "version": v}, "processor": {"id": pid, "state": state}}))
    if state == "RUNNING":
        time.sleep(float(sys.argv[1]) if len(sys.argv) > 1 else 1.2)
    elif out["processor"]["state"] not in ("STOPPED", "STOPPING"):
        sys.exit(1)
