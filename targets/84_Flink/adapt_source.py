"""adapt_source.py <flink source root>: makes the three leak files of 84_Flink compile against the shaded connector in esjob.jar (see fetch.sh). Idempotent; the originals stay as <file>.original."""
import os
import re
import sys

S = "org.apache.flink.elasticsearch6.shaded."
FILES = [
    "flink-connectors/flink-connector-elasticsearch6/src/main/java/org/apache/flink/streaming/connectors/elasticsearch6/Elasticsearch6ApiCallBridge.java",
    "flink-connectors/flink-connector-elasticsearch-base/src/main/java/org/apache/flink/streaming/connectors/elasticsearch/ElasticsearchSinkBase.java",
    "flink-connectors/flink-connector-elasticsearch-base/src/main/java/org/apache/flink/streaming/connectors/elasticsearch/ElasticsearchApiCallBridge.java"
]
CASTS = [("failureHandler.onFailure(request.requests().get(i), failure, -1,", "failureHandler.onFailure((ActionRequest) request.requests().get(i), failure, -1,"),
         ("failureHandler.onFailure(request.requests().get(i), failure, restStatus", "failureHandler.onFailure((ActionRequest) request.requests().get(i), failure, restStatus"),
         ("for (ActionRequest action : request.requests()) {", "for (ActionRequest action : (java.util.List<ActionRequest>) (java.util.List<?>) request.requests()) {")]
for f in FILES:
    p = f"{sys.argv[1]}/{f}"
    if os.path.exists(p + ".original"):
        print("adapted before:", os.path.basename(f))
        continue
    s = o = open(p, encoding="utf-8").read()
    s = re.sub(r"(?<![\w.])(org\.elasticsearch\.|org\.apache\.http\.)", lambda m: S + m.group(1), s)
    if f.endswith("ElasticsearchSinkBase.java"):
        for a, b in CASTS:
            if s.count(a) != 1:
                sys.exit(f"{f}: expected one '{a}', found {s.count(a)}")
            s = s.replace(a, b)
    open(p + ".original", "w", encoding="utf-8").write(o)
    open(p, "w", encoding="utf-8").write(s)
    print("adapted:", os.path.basename(f))
