#!/bin/bash
# 74_Hive boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline|aj|rm> <fd_limit>
# Apache Hive 3.1.2 LLAP daemon (HIVE-24569): LlapWrappedAppender.setupAppenderIfRequired opens a new per-query log file for a late log event of a query whose appender the
# purge policy already removed (queryComplete), and nothing closes it. The tarball has no launcher for the daemon: the class path is the one of the survey (conf, hive lib, Tez 0.9.1
# jars, Hadoop 3.1.0 jars; fetch.sh copies the last two into <dist>/ext). No ZooKeeper, no YARN (fixed registry hive.llap.daemon.service.hosts=localhost).
# HEAP: the tarball ships no daemon launcher and so no heap flag, and none is passed (user decision 2026-12-11). The older claim that the daemon's headroom check fails at start without -Xmx
# was re-tested on 2026-12-11 inside the running container: with no -Xmx the daemon passed the startup memory check (default heap 29.97 GB, 8 executors, 1.5 GB headroom) and stopped only on a port clash. Modes: baseline = stock tree; aj = BASE leg (hive-llap-server and log4j-core jars woven with the
# call-site timing aspect); rm = MELT leg (woven, statically instrumented by rm-all.jar, plus the RM javaagent).
set -u
MODE="${1:?baseline|aj|rm}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-hive-3.1.2-bin
OPTS=()
case "$MODE" in
  baseline) ;;
  aj|rm)
    [ "$MODE" = "rm" ] && DIST="$DIST-melt" || DIST="$DIST-aj"
    M="/work/$DIST/melt"
    [ -f "$M/stamp.json" ] || { echo "BOOT_FAILED: $M/stamp.json missing (run scripts/rq/build_melt.py 74_Hive)" >&2; exit 1; }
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

# a daemon of an earlier boot may still run in this container: stop it and wait until it is gone
pkill -9 -f "hive.llap.daemon.impl.LlapDaemon" >/dev/null 2>&1
for _w in $(seq 1 30); do pgrep -f "hive.llap.daemon.impl.LlapDaemon" >/dev/null 2>&1 || break; sleep 1; done
sleep 1

H="/work/$DIST"
rm -rf /work/llap-local /work/tmp "$LOG_DIR/llap"
mkdir -p /work/llap-local /work/tmp "$LOG_DIR/llap"
CP="$H/llapconf:$H/lib/*:$H/ext/tez/*:$H/ext/hadoop/*"
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (netty: Failed to create a selector, Too many open files (LLAP daemon)); results/boot_noapc_2026-12-08/74_Hive_base.json.
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( cd "$H"; ulimit -n "$FD_LIMIT"; exec setsid "$JAVA_HOME/bin/java" -cp "$CP" -Dllap.daemon.root.logger=query-routing -Dllap.daemon.log.dir="$LOG_DIR/llap" \
    -Dllap.daemon.log.file=llapdaemon.log -Dllap.daemon.historylog.file=llapdaemon_history.log -Djava.io.tmpdir=/work/tmp "${OPTS[@]}" \
    org.apache.hadoop.hive.llap.daemon.impl.LlapDaemon ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 90); do
  (exec 3<>/dev/tcp/127.0.0.1/15001) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
  pgrep -f "hive.llap.daemon.impl.LlapDaemon" >/dev/null 2>&1 || [ "$i" -lt 5 ] || break
done
SERVER_PID="$(pgrep -f 'hive.llap.daemon.impl.LlapDaemon' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
