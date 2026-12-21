#!/bin/bash
# 68_Derby_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Derby 10.4.2.0 network server (DERBY-3883): LOBStreamControl.replaceBytes leaves the old temporary LOB file open when the replaced block reaches the last byte (Clob.setString twice).
# BASELINE ONLY: the aj / rm legs exist only in MELT_bench. Shipped JVM heap. Started with -noSecurityManager (the Basic security policy of 10.4 denies listening on
# localhost:1527). State (/work/data, /work/tmp) is wiped at every boot; prepare.sh creates the database lobdb with one Clob row.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=1527
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=db-derby-10.4.2.0-bin
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/derbyrun.jar/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/derbyrun.jar/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/data /work/tmp
mkdir -p /work/data /work/tmp "$LOG_DIR"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
CMD=("$JAVA_HOME/bin/java" -Djava.io.tmpdir=/work/tmp -Dderby.system.home=/work/data -jar "/work/$DIST/lib/derbyrun.jar" server start -noSecurityManager -h 127.0.0.1 -p $PORT)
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
