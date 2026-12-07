#!/bin/bash
# 24_CrateDB boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline|aj|rm> <fd_limit>
# CrateDB 5.0.1 (PR 13029): OsProbe.getCgroupHierarchy walks the cgroup tree with Files.walk and never closes the stream: 4 directory fds stay open per probe (probe cached for 1 s).
# The container has the host cgroup namespace (scenario.json "docker": otherwise /sys/fs/cgroup has no sub-directory, the glob never matches and nothing leaks).
# CrateDB refuses to run as root: the server runs as uid 1000 (setpriv). Launcher bin/crate_img (fetch.sh) uses the image JDK (21, patched build mounted at JDK_HOME).
# Modes: baseline = stock tree; aj = BASE leg (lib/crate-server.jar woven); rm = MELT leg (woven, statically instrumented by rm-all.jar, plus the RM javaagent).
# ActiveProcessorCount=8: on the 512-CPU host netty makes 2 x 512 event loops and the start fails with "timerfd_create() failed: Too many open files" at nofile 1024. Shipped heap (-Xms256m).
set -u
MODE="${1:?baseline|aj|rm}"
FD_LIMIT="${2:?fd_limit}"
PORT=4200
STATE_DIR=/work/run
LOG_DIR=/logs
DIST=crate-5.0.1
OPTS=(-XX:ActiveProcessorCount=8)
case "$MODE" in
  baseline) ;;
  aj|rm)
    [ "$MODE" = "rm" ] && DIST="$DIST-melt" || DIST="$DIST-aj"
    M="/work/$DIST/melt"
    [ -f "$M/stamp.json" ] || { echo "BOOT_FAILED: $M/stamp.json missing (run scripts/rq/build_melt.py 24_CrateDB)" >&2; exit 1; }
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

# a server of an earlier boot may still run in this container: stop it and wait until it is gone
pkill -9 -f "io.crate.bootstrap.CrateDB" >/dev/null 2>&1
for _w in $(seq 1 30); do pgrep -f "io.crate.bootstrap.CrateDB" >/dev/null 2>&1 || break; sleep 1; done
sleep 1

rm -rf "$STATE_DIR"
mkdir -p "$STATE_DIR/data" "$STATE_DIR/logs" "$LOG_DIR"
chown -R 1000:1000 "$STATE_DIR"
# the server runs as uid 1000 and writes the EMFILE note, the aspect log and the RM log: those directories must be writable for it
for p in "${EMFILE_NOTE_FILE:-}" "${AJ_LOG_FILE:-}" "${RM_LOG_DIR:-}"; do
  [ -n "$p" ] || continue
  d="$p"; [ -d "$p" ] || d="$(dirname "$p")"
  mkdir -p "$d"; chmod a+rwx "$d"
  [ -f "$p" ] && chmod a+rw "$p"
done
chmod a+rwx "$LOG_DIR" 2>/dev/null
# the launcher writes gc.log into $CRATE_HOME/logs
mkdir -p "/work/$DIST/logs"; chmod a+rwx "/work/$DIST/logs"
export IMG_JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-21-openjdk-amd64}" JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-21-openjdk-amd64}"
export CRATE_JAVA_OPTS="${OPTS[*]}" CRATE_HOME="/work/$DIST" HOME="$STATE_DIR"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
chmod a+rw "$LOG_DIR" 2>/dev/null; touch "$BOOT_LOG"; chmod a+rw "$BOOT_LOG"
# auth.host_based.enabled=false: the shipped crate.yml trusts user crate only from the local host, and the generator is another host (it would get 401).
# discovery.type=single-node: the generator is in another container, so the node must listen on a non-loopback address, which switches the production bootstrap checks on (nofile >= 65536 would fail)
( cd "/work/$DIST" && ulimit -n "$FD_LIMIT" && exec setsid setpriv --reuid=1000 --regid=1000 --clear-groups \
    "/work/$DIST/bin/crate_img" "-Cpath.home=/work/$DIST" "-Cpath.data=$STATE_DIR/data" "-Cpath.logs=$STATE_DIR/logs" \
    -Cdiscovery.type=single-node -Cnetwork.host=0.0.0.0 -Cauth.host_based.enabled=false ) < /dev/null >> "$BOOT_LOG" 2>&1 &
SERVER_PID=$!
BOOT_OK="no"
for i in $(seq 1 150); do
  if curl -s -o /dev/null -m 2 "http://127.0.0.1:$PORT/"; then BOOT_OK="yes"; break; fi
  kill -0 "$SERVER_PID" 2>/dev/null || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; kill -9 "$SERVER_PID" 2>/dev/null; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
