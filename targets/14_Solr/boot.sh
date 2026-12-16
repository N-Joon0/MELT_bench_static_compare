#!/bin/bash
# 14_Solr boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Solr 3.5.0 example (Jetty 6, java -jar start.jar): the admin page (index.jsp) calls ShowFileRequestHandler.getFileContents("admin-extra.html"), which leaves the file open.
# BASELINE ONLY for now: aj / rm legs are added when the MELT side is built. Shipped JVM heap (no flags). scenarios/14_Solr/fetch.sh swaps the JSP compiler for ecj (JDK 11).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8983
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-solr-3.5.0
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/start.jar/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/start.jar/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

cd "/work/$DIST/example" || exit 1
rm -rf solr/data work /work/tmp
mkdir -p /work/tmp "$LOG_DIR"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT" && exec setsid "$JAVA_HOME/bin/java" -Djava.io.tmpdir=/work/tmp -jar start.jar ) < /dev/null >> "$BOOT_LOG" 2>&1 &
SERVER_PID=$!
BOOT_OK="no"
for i in $(seq 1 120); do
  if [ "$(curl -s -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/solr/admin/ping")" = "200" ]; then BOOT_OK="yes"; break; fi
  kill -0 "$SERVER_PID" 2>/dev/null || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" >&2; kill -9 "$SERVER_PID" 2>/dev/null; exit 1; fi
sleep 2
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
