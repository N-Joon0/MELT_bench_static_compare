#!/bin/bash
# 18_Hadoop_3 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline|aj|rm> <fd_limit>
# Apache Hadoop 0.15.3 (HADOOP-2098): JobHistory.JobInfo.logSubmitted opens the job history writer (and the job conf FileOutputStream) when a job is submitted; for a job without map tasks the
# writer is never closed. Only the JobTracker runs (local file system, no TaskTracker, no NameNode). Clients are run by trigger.sh from the pristine tree.
# Modes: baseline = stock tree; aj = BASE leg (hadoop-0.15.3-core.jar woven with the call-site timing aspect); rm = MELT leg (woven, statically instrumented by rm-all.jar, plus the RM javaagent).
# Legs are built by scripts/rq/build_melt.py (melt.json "mirror": the pristine tree is also in the MELT container). Shipped bin/hadoop heap (-Xmx1000m).
set -u
MODE="${1:?baseline|aj|rm}"
FD_LIMIT="${2:?fd_limit}"
PORT=9001
STATE_DIR=/work/run
LOG_DIR=/logs
JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=hadoop-0.15.3
OPTS=()   # no ActiveProcessorCount (MELT_bench 74ee85f: only where a boot test without it fails; 18 boots without it)
case "$MODE" in
  baseline) ;;
  aj|rm)
    [ "$MODE" = "rm" ] && DIST="$DIST-melt" || DIST="$DIST-aj"
    M="/work/$DIST/melt"
    [ -f "$M/stamp.json" ] || { echo "BOOT_FAILED: $M/stamp.json missing (run scripts/rq/build_melt.py 18_Hadoop_3)" >&2; exit 1; }
    BCP="$M/melt-aj.jar:$M/aspectjrt.jar"
    MELT_FLAGS=(-Dmelt.aj.log="${AJ_LOG_FILE:-/logs/aj.bin}")
    if [ "$MODE" = "rm" ]; then
      BCP="$M/rm-all.jar:$BCP"
      mkdir -p "${RM_LOG_DIR:-/logs/rm}"
      MELT_FLAGS+=(--add-opens java.base/sun.nio.ch=ALL-UNNAMED --add-opens java.base/sun.nio.fs=ALL-UNNAMED --add-opens java.base/java.io=ALL-UNNAMED
                   "-javaagent:$M/rm-all.jar" -DLOG_BASE="${RM_LOG_DIR:-/logs/rm}" -DLOG_NAME=rm.log -DLOG_LEVEL=DEBUG \
                   "-Dlog4j2.configurationFile=jar:file:$M/rm-all.jar!/log4j2.xml" "-Drm.reclaimBatchSize=${RM_RECLAIM_BATCH:-102}")
      [ -z "${RM_EXTRA_OPTS:-}" ] || { read -ra _x <<< "$RM_EXTRA_OPTS"; MELT_FLAGS+=("${_x[@]}"); }
    fi
    OPTS+=("-Xbootclasspath/a:$BCP" "${MELT_FLAGS[@]}")
    ;;
  *) echo "BOOT_FAILED: unsupported mode $MODE" >&2; exit 1 ;;
esac

# a JobTracker of an earlier boot may still run in this container: stop it and wait until it is gone
pkill -9 -f "org.apache.hadoop.mapred.JobTracker" >/dev/null 2>&1
for _w in $(seq 1 30); do pgrep -f "org.apache.hadoop.mapred.JobTracker" >/dev/null 2>&1 || break; sleep 1; done
sleep 1

rm -rf "$STATE_DIR" /work/hadoop-tmp /work/out /work/client_logs
mkdir -p "$STATE_DIR/logs" /work/hadoop-tmp /work/emptyin /logs
export JAVA_HOME HADOOP_LOG_DIR="$STATE_DIR/logs" HADOOP_PID_DIR="$STATE_DIR" HADOOP_OPTS="${OPTS[*]}"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( cd "/work/$DIST" && ulimit -n "$FD_LIMIT" && exec setsid bin/hadoop jobtracker ) < /dev/null >> "$BOOT_LOG" 2>&1 &
SERVER_PID=$!
BOOT_OK="no"
for i in $(seq 1 90); do
  (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null && { BOOT_OK="yes"; break; }
  kill -0 "$SERVER_PID" 2>/dev/null || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; kill -9 "$SERVER_PID" 2>/dev/null; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
