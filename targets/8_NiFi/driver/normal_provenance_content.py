#!/usr/bin/env python3
"""8_NiFi normal trigger (search candidate): download the content of a provenance event (REST .../provenance/events/{id}/content/output). The content claim is read from the content
repository and the event from the provenance index. Needs events: it first runs normal_getfile_drain.py (one dropped file consumed by the GetFile processor). The provenance query is
deleted again (NiFi keeps at most 10 queries). Usage: normal_provenance_content.py <unique>"""
import json, os, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

C = "http://127.0.0.1:8080/nifi-api/controller/"
u = sys.argv[1] if len(sys.argv) > 1 else "0"
r = subprocess.run(["python3", os.path.join(os.path.dirname(os.path.abspath(__file__)), "normal_getfile_drain.py"), u])
if r.returncode:
    sys.exit(r.returncode)


def call(method, url, form=None):
    data = urllib.parse.urlencode(form).encode() if form is not None else None
    h = {"Accept": "application/json"}
    if data is not None:
        h["Content-Type"] = "application/x-www-form-urlencoded"
    with urllib.request.urlopen(urllib.request.Request(url, method=method, data=data, headers=h), timeout=30) as resp:
        return resp.read()


def query():
    q = json.loads(call("POST", C + "provenance", {"maxResults": "5"}))["provenance"]
    qid = q["id"]
    try:
        for _ in range(100):
            if q.get("finished"):
                break
            time.sleep(0.1)
            q = json.loads(call("GET", C + "provenance/" + qid))["provenance"]
        return list(q["results"]["provenanceEvents"])
    finally:
        try:
            call("DELETE", C + "provenance/" + qid)
        except Exception:
            pass


for _ in range(40):          # the provenance index lags behind the GetFile event for a moment (first trigger after boot); not every event has an output content
    try:
        events = query()
    except urllib.error.HTTPError:      # 409 while the provenance repository is still starting up (first trigger after boot)
        events = []
    for ev in events:
        try:
            body = call("GET", C + "provenance/events/%s/content/output" % ev["eventId"])
        except Exception:
            continue
        sys.exit(0 if len(body) > 0 else 3)
    time.sleep(0.25)
sys.exit(2)
