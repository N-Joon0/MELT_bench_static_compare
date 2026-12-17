#!/usr/bin/env python3
# Asks Elasticsearch for the embedded documents (extractionLevel 1) of the Datashare index and writes ONE "<document id> <root document id>" line per root document to the file given as
# argument (the trigger pops one line per request, so every request hits a root zip whose artifact cache entry is still empty). Usage: make_pairs.py <out file> [es url] [index]
import json, sys, urllib.request
out = sys.argv[1]
es = sys.argv[2] if len(sys.argv) > 2 else "http://127.0.0.1:9200"
idx = sys.argv[3] if len(sys.argv) > 3 else "local-datashare"
req = urllib.request.Request("%s/%s/_search?size=10000&_source=rootDocument,extractionLevel" % (es, idx), data=json.dumps({"query": {"term": {"extractionLevel": 1}}}).encode(),
                             headers={"Content-Type": "application/json"})
hits = json.load(urllib.request.urlopen(req, timeout=60))["hits"]["hits"]
seen = {}
for h in hits:
    root = h["_source"].get("rootDocument") or h.get("_routing")
    if root and root not in seen:
        seen[root] = h["_id"]
with open(out, "w") as f:
    for root, _id in sorted(seen.items()):
        f.write("%s %s\n" % (_id, root))
print(len(seen), "root documents with an embedded document")
