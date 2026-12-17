#!/bin/bash
# 70_Geode_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline|aj|rm> <fd_limit>
# Apache Geode 1.14.4 on JDK 11, started with gfsh like the survey: locator `loc` (port 10334, pristine tree) and cache server `s1` (port 40404). Lead R13-12: gfsh `export logs` runs LogExporter.findFiles on
# the member, which leaks the Files.list directory stream. ONLY the server s1 is the leaking JVM: it alone is started from the tree of the mode (woven geode-core, RM agent) and carries the marker
# -Dmelt.node=s1 (process_match); the locator is started from the pristine tree without EMFILE notes. Both run with the fd limit of the leg. Shipped heap policy, no ActiveProcessorCount flag (boot test 2026-12-08: starts without it).
# State is wiped at every boot. gfsh returns after `start locator` / `start server`; the JVMs it launches inherit the limit of the subshell.
# Modes: baseline = stock tree; aj = BASE leg (lib/geode-core-1.14.4.jar woven with the call-site timing aspect); rm = MELT leg (woven, statically instrumented by rm-all.jar, plus the RM javaagent).
set -u
MODE="${1:?baseline|aj|rm}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
PRISTINE=/work/apache-geode-1.14.4
DIST=apache-geode-1.14.4
OPTS=()
case "$MODE" in
  baseline) ;;
  aj|rm)
    [ "$MODE" = "rm" ] && DIST="$DIST-melt" || DIST="$DIST-aj"
    M="/work/$DIST/melt"
    [ -f "$M/stamp.json" ] || { echo "BOOT_FAILED: $M/stamp.json missing (run scripts/rq/build_melt.py 70_Geode_2)" >&2; exit 1; }
    BCP="$M/melt-aj.jar:$M/aspectjrt.jar"
    OPTS=(-Dmelt.aj.log="${AJ_LOG_FILE:-/logs/aj.bin}")
    if [ "$MODE" = "rm" ]; then
      BCP="$M/rm-all.jar:$BCP"
      mkdir -p "${RM_LOG_DIR:-/logs/rm}"
      OPTS+=(--add-opens=java.base/sun.nio.ch=ALL-UNNAMED --add-opens=java.base/sun.nio.fs=ALL-UNNAMED --add-opens=java.base/java.io=ALL-UNNAMED
             "-javaagent:$M/rm-all.jar" -DLOG_BASE="${RM_LOG_DIR:-/logs/rm}" -DLOG_NAME=rm.log -DLOG_LEVEL=DEBUG
             "-Dlog4j2.configurationFile=jar:file:$M/rm-all.jar!/log4j2.xml" "-Drm.reclaimBatchSize=${RM_RECLAIM_BATCH:-102}")
      [ -z "${RM_EXTRA_OPTS:-}" ] || { read -ra _x <<< "$RM_EXTRA_OPTS"; OPTS+=("${_x[@]}"); }
    fi
    OPTS=("-Xbootclasspath/a:$BCP" "${OPTS[@]}")
    ;;
  *) echo "BOOT_FAILED: unsupported mode $MODE" >&2; exit 1 ;;
esac

# JVMs of an earlier boot may still run in this container: stop them and wait until they are gone
for _p in $(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/data /work/tmp
mkdir -p /work/data/loc /work/data/s1 /work/tmp "$LOG_DIR"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
SRV="start server --name=s1 --dir=/work/data/s1 --server-port=40404 --locators=localhost[10334] --J=-Dmelt.node=s1"
for o in "${OPTS[@]}"; do SRV="$SRV --J=$o"; done      # every JVM option of the leg goes to the server through gfsh --J
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
( ulimit -n "$FD_LIMIT"; unset EMFILE_NOTE_FILE; cd /work/data/loc && exec setsid "$PRISTINE/bin/gfsh" -e "start locator --name=loc --port=10334 --dir=/work/data/loc --J=-Dmelt.node=loc" ) < /dev/null >> "$BOOT_LOG" 2>&1
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/10334) 2>/dev/null && break; sleep 1; done
( ulimit -n "$FD_LIMIT"; cd /work/data/s1 && exec setsid "/work/$DIST/bin/gfsh" -e "$SRV" ) < /dev/null >> "$BOOT_LOG" 2>&1
BOOT_OK="no"
for i in $(seq 1 120); do
  (exec 3<>/dev/tcp/127.0.0.1/40404) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/melt.node=s1/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -15 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
