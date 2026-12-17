#!/bin/bash
# 63_Derby boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Derby 10.8.1.2 network server with -Dderby.drda.traceAll=true (DERBY-5418): every client session opens a trace file (DssTrace.startComBufferTrace) that Session.close never closes.
# BASELINE ONLY for now: aj / rm legs are added when the MELT side is built. Shipped JVM heap. Started as `java -jar lib/derbyrun.jar server start -noSecurityManager` (the default security policy
# denies listening on localhost:1527). State (/work/data, /work/trace) is wiped at every boot; prepare.sh creates the database db1.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=1527
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=db-derby-10.8.1.2-bin
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/derbyrun.jar/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/derbyrun.jar/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/data /work/trace /work/tmp
mkdir -p /work/data /work/trace /work/tmp "$LOG_DIR"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
CMD=("$JAVA_HOME/bin/java" -Djava.io.tmpdir=/work/tmp -Dderby.system.home=/work/data -Dderby.drda.traceAll=true -Dderby.drda.traceDirectory=/work/trace
     -jar "/work/$DIST/lib/derbyrun.jar" server start -noSecurityManager)
( cd /work && ulimit -n "$FD_LIMIT" && exec setsid "${CMD[@]}" ) < /dev/null >> "$BOOT_LOG" 2>&1 &
SERVER_PID=$!
BOOT_OK="no"
for i in $(seq 1 90); do
  if (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then BOOT_OK="yes"; break; fi
  kill -0 "$SERVER_PID" 2>/dev/null || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" >&2; kill -9 "$SERVER_PID" 2>/dev/null; exit 1; fi
sleep 1
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
