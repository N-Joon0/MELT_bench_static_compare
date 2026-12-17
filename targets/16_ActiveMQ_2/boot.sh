#!/bin/bash
# 16_ActiveMQ_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache ActiveMQ 5.3.2: the fileserver web app (BlobMessage upload, HTTP PUT of /fileserver/<name>) leaves the FileOutputStream of each uploaded file open.
# BASELINE ONLY for now: aj / rm legs are added when the MELT side is built. bin/activemq of 5.3.x has no start command: it runs in the foreground (setsid in the background here).
# Shipped option line of bin/activemq (-Xmx512M ...) kept. No ActiveProcessorCount flag (boot test 2026-12-08: starts without it). State is wiped at every boot (data/, uploaded blobs).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8161
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-activemq-5.3.2
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/activemq.home=/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/activemq.home=/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf "/work/$DIST/data" /work/tmp
rm -f "/work/$DIST"/webapps/fileserver/blob*.bin
mkdir -p "/work/$DIST/data" /work/tmp "$LOG_DIR"
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( cd "/work/$DIST" && ulimit -n "$FD_LIMIT" && exec setsid bin/activemq ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/activemq.home=/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" >&2; exit 1; fi
sleep 3
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
