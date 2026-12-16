#!/bin/bash
# 2_Artemis boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline|aj|rm> <fd_limit>
# Apache ActiveMQ Artemis 2.16.0 (ARTEMIS-3105): a replicated HA pair (live + backup, static cluster, one container). A large core message sent to the live broker is replicated to the backup, which
# opens its large-message file (ReplicationEndpoint.handleLargeMessageWrite) and never closes it; the leaking JVM is the BACKUP. Nobody consumes. A fresh broker instance is created from the distribution of the leg at every boot (data, journal and large-message files of an earlier boot would change the fd count).
# The clients of the trigger (`artemis producer`, exec adapter) run from a second instance of the PRISTINE distribution (/work/run/client), created here too (melt.json "mirror" puts the pristine tree into both containers).
# Modes: baseline = stock distribution; aj = BASE leg (server jars woven with the call-site timing aspect); rm = MELT leg (woven, statically instrumented by rm-all.jar, plus the RM javaagent).
# Legs are built by scripts/rq/build_melt.py. The broker keeps the shipped -Xms/-Xmx of etc/artemis.profile (changed 2026-12-10, user option A; earlier pilots had them removed). ActiveProcessorCount=4: sized-by-CPU pools would exhaust nofile 1024 at start on the 512-CPU host.
set -u
MODE="${1:?baseline|aj|rm}"
FD_LIMIT="${2:?fd_limit}"
PORT=61616
STATE_DIR=/work/run
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-artemis-2.16.0
MELT_FLAGS=()
case "$MODE" in
  baseline) ;;
  aj|rm)
    [ "$MODE" = "rm" ] && DIST="$DIST-melt" || DIST="$DIST-aj"
    M="/work/$DIST/melt"
    [ -f "$M/stamp.json" ] || { echo "BOOT_FAILED: $M/stamp.json missing (run scripts/rq/build_melt.py 2_Artemis)" >&2; exit 1; }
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
    # rm-all.jar on the boot class path carries log4j2, and jboss-logging (Artemis) then no longer logs through the JBoss LogManager: not one Artemis line is written, also not
    # "Server is now live" (tried: provider=jboss does not help, provider=jdk does: the records go through java.util.logging, whose manager is the JBoss one).
    # Both legs name the provider, so BASE and MELT log the same way.
    MELT_FLAGS=("-Xbootclasspath/a:$BCP" -Dorg.jboss.logging.provider=jdk "${MELT_FLAGS[@]}")
    ;;
  *) echo "BOOT_FAILED: unsupported mode $MODE" >&2; exit 1 ;;
esac

# a broker of an earlier boot may still run in this container: stop it and wait until it is gone
pkill -9 -f "org.apache.activemq.artemis.boot.Artemis" >/dev/null 2>&1
for _w in $(seq 1 30); do pgrep -f "org.apache.activemq.artemis.boot.Artemis" >/dev/null 2>&1 || break; sleep 1; done
sleep 1

rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR" "$LOG_DIR"
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (netty epoll_create1() failed: Too many open files, broker does not start); results/boot_noapc_2026-12-08/2_Artemis_base.json.
export JAVA_TOOL_OPTIONS="-XX:+IgnoreUnrecognizedVMOptions -XX:ActiveProcessorCount=4"
B="$STATE_DIR/broker"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
# the pair: live and backup instances are created with the distribution CLI of the leg (the CLI jars are not woven); each profile then points ARTEMIS_HOME at this leg
CREATE=(--user admin --password admin --allow-anonymous --clustered --replicated --host 127.0.0.1 --cluster-user clu --cluster-password clu --no-web --no-autotune --silent)
LIVE="$STATE_DIR/live"; BACKUP="$STATE_DIR/backup"
"/work/$DIST/bin/artemis" create "$LIVE" "${CREATE[@]}" --staticCluster tcp://127.0.0.1:61716 >> "$BOOT_LOG" 2>&1 \
  || { echo "BOOT_FAILED: artemis create live" >&2; tail -5 "$BOOT_LOG" >&2; exit 1; }
"/work/$DIST/bin/artemis" create "$BACKUP" "${CREATE[@]}" --slave --port-offset 100 --staticCluster tcp://127.0.0.1:61616 >> "$BOOT_LOG" 2>&1 \
  || { echo "BOOT_FAILED: artemis create backup" >&2; tail -5 "$BOOT_LOG" >&2; exit 1; }
for I in "$LIVE" "$BACKUP"; do
  # shipped broker heap (-Xms512M -Xmx2G of etc/artemis.profile) is kept (user decision 2026-12-10, option A)
  mkdir -p "$I/log"
done
if [ ${#MELT_FLAGS[@]} -gt 0 ]; then
  # the leaking JVM is the backup: it writes rm.log; the live broker writes rm_live.log (two JVMs must not append to one file)
  printf 'JAVA_ARGS="$JAVA_ARGS %s"\n' "${MELT_FLAGS[*]/-DLOG_NAME=rm.log/-DLOG_NAME=rm_live.log}" >> "$LIVE/etc/artemis.profile"
  printf 'JAVA_ARGS="$JAVA_ARGS %s"\n' "${MELT_FLAGS[*]}" >> "$BACKUP/etc/artemis.profile"
fi
# client instance of the pristine distribution: small heap, own log directory (the `artemis producer` JVMs must not write the brokers' files)
CI="$STATE_DIR/client"
"/work/apache-artemis-2.16.0/bin/artemis" create "$CI" --user admin --password admin --allow-anonymous --host 127.0.0.1 --no-web --no-autotune --silent >> "$BOOT_LOG" 2>&1 \
  || { echo "BOOT_FAILED: artemis create (client instance)" >&2; exit 1; }
sed -i 's/ -Xms[0-9A-Za-z]*//; s/ -Xmx[0-9A-Za-z]*//' "$CI/etc/artemis.profile"
printf 'JAVA_ARGS="$JAVA_ARGS -Xmx256m -XX:ActiveProcessorCount=2"\n' >> "$CI/etc/artemis.profile"
( ulimit -n "$FD_LIMIT"; exec setsid "$LIVE/bin/artemis" run ) < /dev/null >> "$BOOT_LOG" 2>&1 &
LIVE_PID=$!
BOOT_OK="no"
for i in $(seq 1 90); do
  if grep -q "AMQ221007: Server is now live" "$BOOT_LOG" 2>/dev/null; then BOOT_OK="yes"; break; fi
  kill -0 "$LIVE_PID" 2>/dev/null || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED: live" >&2; tail -8 "$BOOT_LOG" >&2; kill -9 "$LIVE_PID" 2>/dev/null; exit 1; fi
BACKUP_LOG="$LOG_DIR/boot_backup_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT"; exec setsid "$BACKUP/bin/artemis" run ) < /dev/null >> "$BACKUP_LOG" 2>&1 &
BACKUP_PID=$!
BOOT_OK="no"
for i in $(seq 1 120); do
  if grep -q "AMQ221024" "$BACKUP_LOG" 2>/dev/null || grep -q "AMQ221031" "$BACKUP_LOG" 2>/dev/null; then BOOT_OK="yes"; break; fi   # backup synchronized with live / announced
  kill -0 "$BACKUP_PID" 2>/dev/null || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED: backup" >&2; tail -8 "$BACKUP_LOG" >&2; kill -9 "$LIVE_PID" "$BACKUP_PID" 2>/dev/null; exit 1; fi
echo "PID=$LIVE_PID"
echo "BOOT_LOG=$BOOT_LOG"
