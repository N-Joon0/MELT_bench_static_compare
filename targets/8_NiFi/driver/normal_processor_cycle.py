#!/usr/bin/env python3
"""8_NiFi normal trigger (search candidate): create a LogAttribute processor in the root group and delete it again (REST). Class loading of the processor from its NAR and the flow.xml.gz
saves are the file activity. Usage: normal_processor_cycle.py <unique>"""
import json, sys, time, urllib.error, urllib.parse, urllib.request

C = "http://127.0.0.1:8080/nifi-api/controller/"
P = C + "process-groups/root/processors/"
cid = open("/work/run/client.id").read().strip()


def req(method, url, form=None, q=None):
    data = urllib.parse.urlencode(form).encode() if form is not None else None
    h = {"Accept": "application/json"}
    if data is not None:
        h["Content-Type"] = "application/x-www-form-urlencoded"
    with urllib.request.urlopen(urllib.request.Request(url + (("?" + urllib.parse.urlencode(q)) if q else ""), method=method, data=data, headers=h), timeout=30) as r:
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


out = with_rev(lambda v: req("POST", P, form={"name": "pc" + (sys.argv[1] if len(sys.argv) > 1 else "0"), "type": "org.apache.nifi.processors.standard.LogAttribute", "x": "700", "y": "100",
                                                "clientId": cid, "version": str(v)}))
pid = out["processor"]["id"]
time.sleep(0.2)
with_rev(lambda v: req("DELETE", P + pid, q={"clientId": cid, "version": str(v)}))
time.sleep(1.0)
