#!/bin/bash
# 50_Defold boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Defold Extender 2.12.1 (server, AsyncBuilder.java): the scheduled AsyncBuilder.cleanUnusedResults lists the job-result directory with Files.list and never closes the stream; UnixDirectoryStream
# has no Cleaner, so the fd is never reclaimed by the GC. The jar is class file 69 (Java 25): started on JDK 25 (JDK_HOME is the JDK 25 mount /jdks/jdk25; JDK 21 fails with
# UnsupportedClassVersionError). Shipped JVM defaults, no heap flags. NOT SHIPPED SETTING: Spring argument --extender.job-result.cleanup-period=1000 (ms) as in step E of the survey, so that the
# cleanup runs every second (the shipped period is much longer). The job-result directory /tmp/results (container fs) is removed after the boot and created and removed again by every trigger.
# BASELINE ONLY for now: aj / rm legs are added when the MELT side is built.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=9000
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/jdks/jdk25}"
export PATH="$JAVA_HOME/bin:$PATH"
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/extender-2.12.1.jar/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/extender-2.12.1.jar/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/tmp /work/run /tmp/results
mkdir -p /work/tmp /work/run "$LOG_DIR"
export JAVA_TOOL_OPTIONS="-Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
cd /work/run || exit 1
( ulimit -n "$FD_LIMIT" && exec setsid "$JAVA_HOME/bin/java" -jar /work/extender-2.12.1.jar --extender.job-result.cleanup-period=1000 ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 180); do
  if (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/extender-2.12.1.jar/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -15 "$BOOT_LOG" >&2; exit 1; fi
rm -rf /tmp/results
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
