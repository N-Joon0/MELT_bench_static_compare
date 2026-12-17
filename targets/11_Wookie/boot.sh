#!/bin/bash
# 11_Wookie boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Wookie 0.9.1 standalone: WidgetAdminServlet UPLOADWIDGET leaves the ZipFile of the uploaded widget open (W3CWidgetFactory.parse -> processWidgetPackage).
# BASELINE ONLY for now: aj / rm legs are added when the MELT side is built (ZipFile is a no-op for RM on JDK 9+, see targets_spec rm_coverage). Shipped JVM heap (startup.sh sets no flags).
# State (widgetDatabase, uploaded and unpacked widgets) is removed at every boot; the server creates it again.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8080
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=apache-wookie-0.9.1-incubating-standalone
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/org.apache.wookie.server.Start/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.wookie.server.Start/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

cd "/work/$DIST" || exit 1
rm -rf widgetDatabase wservices upload /work/tmp
mkdir -p /work/tmp "$LOG_DIR"
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT" && exec setsid bash ./startup.sh ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 180); do
  if [ "$(curl -s -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/wookie/")" != "000" ]; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.wookie.server.Start/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" >&2; exit 1; fi
sleep 3
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
