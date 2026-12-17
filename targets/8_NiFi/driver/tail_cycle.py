#!/usr/bin/env python3
"""8_NiFi trigger: start the TailFile processor (id in /work/run/proc.id), let it run for a number of onTrigger rounds (schedule 1 s), stop it.
Usage: tail_cycle.py <seconds_running>. NiFi 0.4.1 REST: GET /controller/revision for the current revision number, then a JSON PUT with state RUNNING / STOPPED."""
import json, sys, time, urllib.request

B = "http://127.0.0.1:8080/nifi-api/controller/process-groups/root/processors/"
pid = open("/work/run/proc.id").read().strip()
cid = open("/work/run/client.id").read().strip()


def call(method, body=None):
    req = urllib.request.Request(B + pid, method=method, data=None if body is None else json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json", "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read())


def set_state(state):
    with urllib.request.urlopen("http://127.0.0.1:8080/nifi-api/controller/revision", timeout=20) as r:
        ver = json.loads(r.read())["revision"]["version"]
    out = call("PUT", {"revision": {"clientId": cid, "version": ver}, "processor": {"id": pid, "state": state}})
    return out["processor"]["state"]


run_s = float(sys.argv[1]) if len(sys.argv) > 1 else 1.2
st = set_state("RUNNING")
if st != "RUNNING":
    print("not running after start: %s" % st, file=sys.stderr)
    sys.exit(1)
time.sleep(run_s)
st = set_state("STOPPED")
if st not in ("STOPPED", "STOPPING"):
    print("not stopped: %s" % st, file=sys.stderr)
    sys.exit(1)
