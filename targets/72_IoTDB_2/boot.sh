#!/bin/bash
# 72_IoTDB_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline|aj|rm> <fd_limit>
# Apache IoTDB 0.12.1 (IOTDB-1574): FileReaderManager.get(path, false) opens the reader of an unsealed TsFile for a query; QueryFileManager.removeUsedFilesForQuery decreases the reference
# with isClosed=true, so the reader is never closed. Settings of the survey are in conf/iotdb-engine.properties (fetch.sh). Fresh data and logs at every boot.
# The shipped launcher raises `ulimit -n` to 65535 itself (iotdb-env.sh): after the server is up, prlimit sets nofile to the requested limit (the survey did the same).
# The shipped launcher computes -Xms/-Xmx from the host memory and always sets them: that shipped policy is kept (no flag of ours).
# Modes: baseline = stock tree; aj = BASE leg (iotdb-server and tsfile jars woven with the call-site timing aspect); rm = MELT leg (woven, statically instrumented by rm-all.jar, plus the RM javaagent).
set -u
MODE="${1:?baseline|aj|rm}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-iotdb-0.12.1-server-bin
OPTS=()
case "$MODE" in
  baseline) ;;
  aj|rm)
    [ "$MODE" = "rm" ] && DIST="$DIST-melt" || DIST="$DIST-aj"
    M="/work/$DIST/melt"
    [ -f "$M/stamp.json" ] || { echo "BOOT_FAILED: $M/stamp.json missing (run scripts/rq/build_melt.py 72_IoTDB_2)" >&2; exit 1; }
    BCP="$M/melt-aj.jar:$M/aspectjrt.jar"
    OPTS=(-Dmelt.aj.log="${AJ_LOG_FILE:-/logs/aj.bin}")
    if [ "$MODE" = "rm" ]; then
      BCP="$M/rm-all.jar:$BCP"
      mkdir -p "${RM_LOG_DIR:-/logs/rm}"
      OPTS+=(--add-opens java.base/sun.nio.ch=ALL-UNNAMED --add-opens java.base/sun.nio.fs=ALL-UNNAMED --add-opens java.base/java.io=ALL-UNNAMED
             "-javaagent:$M/rm-all.jar" -DLOG_BASE="${RM_LOG_DIR:-/logs/rm}" -DLOG_NAME=rm.log -DLOG_LEVEL=DEBUG
             "-Dlog4j2.configurationFile=jar:file:$M/rm-all.jar!/log4j2.xml" "-Drm.reclaimBatchSize=${RM_RECLAIM_BATCH:-102}")
      [ -z "${RM_EXTRA_OPTS:-}" ] || { read -ra _x <<< "$RM_EXTRA_OPTS"; OPTS+=("${_x[@]}"); }
    fi
    OPTS=("-Xbootclasspath/a:$BCP" "${OPTS[@]}")
    ;;
  *) echo "BOOT_FAILED: unsupported mode $MODE" >&2; exit 1 ;;
esac

# a server of an earlier boot may still run in this container: stop it and wait until it is gone
pkill -9 -f "org.apache.iotdb.db.service.IoTDB" >/dev/null 2>&1
for _w in $(seq 1 30); do pgrep -f "org.apache.iotdb.db.service.IoTDB" >/dev/null 2>&1 || break; sleep 1; done
sleep 1

H="/work/$DIST"
rm -rf "$H/data" "$H/logs" /work/tmp
mkdir -p "$H/logs" /work/tmp "$LOG_DIR"
export JAVA_TOOL_OPTIONS="-Djava.io.tmpdir=/work/tmp"   # no ActiveProcessorCount (MELT_bench 74ee85f: only where a boot test without it fails; 72 boots without it)
export IOTDB_JMX_OPTS="${OPTS[*]}"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( cd "$H" && exec setsid bash sbin/start-server.sh ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  (exec 3<>/dev/tcp/127.0.0.1/6667) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
  pgrep -f "org.apache.iotdb.db.service.IoTDB" >/dev/null 2>&1 || [ "$i" -lt 5 ] || break
done
SERVER_PID="$(pgrep -f org.apache.iotdb.db.service.IoTDB | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; exit 1; fi
prlimit --pid "$SERVER_PID" --nofile="$FD_LIMIT:$FD_LIMIT" || { echo "BOOT_FAILED: prlimit" >&2; exit 1; }
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
