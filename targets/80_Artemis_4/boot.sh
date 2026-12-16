#!/bin/bash
# 80_Artemis_4 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache ActiveMQ Artemis 2.5.0 (ARTEMIS-2063 family): at journal load, getPersistentSize() on a large message whose file field is null opens its large-message file and never closes it.
# The leak exists only while the broker loads its journal, so the trigger (driver/trigger.sh) sends durable large messages and RESTARTS the broker; fds of the earlier JVM are gone with it.
# BASELINE ONLY for now. Shipped profile (-Xms512M -Xmx2G) kept. A fresh broker instance is created at every boot. ActiveProcessorCount=4 is NEEDED: boot test 2026-12-09 without it fails at nofile 1024 on the 512-CPU host (netty "failed to create a child event loop", EpollEventLoop newEpollCreate EMFILE; logs/base/boot_baseline_1796793616.log).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=/work/apache-artemis-2.5.0
STATE=/work/run
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
pkill -9 -f "org.apache.activemq.artemis.boot.Artemis" >/dev/null 2>&1
for _w in $(seq 1 30); do pgrep -f "org.apache.activemq.artemis.boot.Artemis" >/dev/null 2>&1 || break; sleep 1; done
sleep 1
rm -rf "$STATE"; mkdir -p "$STATE" "$LOG_DIR"
# restart.sh needs the fd limit and the environment of this boot (EMFILE_NOTE_FILE of the patched JDK)
echo "$FD_LIMIT" > "$STATE/fdlimit"
printf 'export EMFILE_NOTE_FILE=%q\n' "${EMFILE_NOTE_FILE:-}" > "$STATE/env.sh"
export JAVA_TOOL_OPTIONS="-XX:+IgnoreUnrecognizedVMOptions -XX:ActiveProcessorCount=4"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
"$DIST/bin/artemis" create "$STATE/broker" --user a --password a --allow-anonymous --no-web --no-autotune --silent >> "$BOOT_LOG" 2>&1 \
  || { echo "BOOT_FAILED: artemis create" >&2; tail -5 "$BOOT_LOG" >&2; exit 1; }
mkdir -p "$STATE/broker/log"
( ulimit -n "$FD_LIMIT"; exec setsid "$STATE/broker/bin/artemis" run ) < /dev/null >> "$BOOT_LOG" 2>&1 &
SERVER_PID=$!
BOOT_OK="no"
for i in $(seq 1 90); do
  if grep -q "AMQ221007: Server is now live" "$BOOT_LOG" 2>/dev/null; then BOOT_OK="yes"; break; fi
  kill -0 "$SERVER_PID" 2>/dev/null || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; kill -9 "$SERVER_PID" 2>/dev/null; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
