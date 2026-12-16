#!/bin/bash
# 10_Zeppelin (ZEPPELIN-6256), inside the container: trigger.sh ; one trigger = restart of the Spark interpreter setting (REST PUT /api/interpreter/setting/restart/spark) and one run of the paragraph
# `%spark println(sc.version)` of the note made by prepare.sh. Every launch of the Spark interpreter runs detectSparkScalaVersion in the server JVM and leaves one fd (a temp file) open.
# Exit 0 when the paragraph finished without error.
set -u
B=http://127.0.0.1:8080/api
NID=$(cat /work/run/note_id); PID=$(cat /work/run/para_id)
curl -s -m 60 -o /dev/null -X PUT $B/interpreter/setting/restart/spark || { echo "restart failed" >&2; exit 1; }
R=$(curl -s -m 170 -X POST $B/notebook/run/$NID/$PID)
echo "$R" | grep -q '"status":"OK"' || { echo "run failed: $(echo "$R" | head -c 300)" >&2; exit 1; }
