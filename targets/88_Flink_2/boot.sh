#!/bin/bash
# 88_Flink_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Flink 1.13.5 standalone cluster (JobManager + one TaskManager, started by bin/start-cluster.sh), FLINK-24728: the bulk-writer OutputFormat of FileSystemTableSink never closes the
# output stream, so every batch INSERT into a filesystem/avro table leaves the part file open in the TaskManager. conf/flink-conf.yaml = shipped file + env.pid.dir, env.log.dir, rest.port,
# rebuilt from flink-conf.yaml.orig at every boot. Shipped memory sizes kept (TaskManager -Xmx536870902). BASELINE ONLY for now: aj / rm legs are added when the MELT side is built.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8081
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=flink-1.13.5
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/org.apache.flink/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.flink/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

cd "/work/$DIST" || exit 1
C=conf/flink-conf.yaml
[ -f $C.orig ] || cp $C $C.orig
{ cat $C.orig; printf 'env.pid.dir: /work/run\nenv.log.dir: %s\nrest.port: %s\nrest.bind-address: 0.0.0.0\n' "$LOG_DIR" "$PORT"; } > $C
rm -rf /work/run /work/out /work/out3 /work/tmp
mkdir -p /work/run /work/out /work/tmp "$LOG_DIR"
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (failed to create a child event loop, Too many open files); results/boot_noapc_2026-12-08/88_Flink_2_base.json.
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT" && exec bin/start-cluster.sh ) < /dev/null >> "$BOOT_LOG" 2>&1
BOOT_OK="no"
for i in $(seq 1 120); do
  if curl -sf -m 3 "http://127.0.0.1:$PORT/taskmanagers" 2>/dev/null | grep -q '"slotsNumber"'; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/TaskManagerRunner/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" >&2; ls "$LOG_DIR" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
