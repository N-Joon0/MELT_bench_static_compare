#!/usr/bin/env python3
"""8_NiFi normal trigger (search candidate): change the comments of the prepared TailFile processor (stopped) through REST. NiFi 0.4.1 persists the flow (conf/flow.xml.gz) after every change.
Does not start the processor and does not touch its Rolling Filename Pattern. Usage: normal_flow_touch.py <unique>"""
import json, sys, time, urllib.request

B = "http://127.0.0.1:8080/nifi-api/controller/"
pid = open("/work/run/proc.id").read().strip()
cid = open("/work/run/client.id").read().strip()
u = sys.argv[1] if len(sys.argv) > 1 else "0"
with urllib.request.urlopen(B + "revision", timeout=20) as r:
    ver = json.loads(r.read())["revision"]["version"]
body = {"revision": {"clientId": cid, "version": ver}, "processor": {"id": pid, "config": {"comments": "normal touch " + u}}}
req = urllib.request.Request(B + "process-groups/root/processors/" + pid, method="PUT", data=json.dumps(body).encode(),
                             headers={"Content-Type": "application/json", "Accept": "application/json"})
with urllib.request.urlopen(req, timeout=20) as r:
    out = json.loads(r.read())
time.sleep(1.0)      # NiFi coalesces flow saves (write delay): wait so that every trigger gets its own flow.xml.gz write
sys.exit(0 if out["processor"]["config"].get("comments") == "normal touch " + u else 1)
