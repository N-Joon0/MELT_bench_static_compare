#!/bin/bash
# 25_Artemis_3 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline|aj|rm> <fd_limit>
# Apache ActiveMQ Artemis 2.18.0 (ARTEMIS-3467): an AMQP large message (above 100 KB) keeps its large-message file open (ProtonAbstractReceiver.onMessage never calls releaseResources) as long as the
# message waits in a queue; nobody consumes. A fresh broker instance is created from the distribution of the leg at every boot (data, journal and large-message files of an earlier boot would change the fd count).
# The clients of the trigger (`artemis producer`, exec adapter) run from a second instance of the PRISTINE distribution (/work/run/client), created here too (melt.json "mirror" puts the pristine tree into both containers).
# Modes: baseline = stock distribution; aj = BASE leg (server jars woven with the call-site timing aspect); rm = MELT leg (woven, statically instrumented by rm-all.jar, plus the RM javaagent).
# Legs are built by scripts/rq/build_melt.py. The broker keeps the shipped -Xms/-Xmx of etc/artemis.profile (changed 2026-12-21 as in MELT_bench; the old reference runs had them removed). ActiveProcessorCount=4: sized-by-CPU pools would exhaust nofile 1024 at start on the 512-CPU host.
set -u
MODE="${1:?baseline|aj|rm}"
FD_LIMIT="${2:?fd_limit}"
PORT=5672
STATE_DIR=/work/run
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-artemis-2.18.0
MELT_FLAGS=()
case "$MODE" in
  baseline) ;;
  aj|rm)
    [ "$MODE" = "rm" ] && DIST="$DIST-melt" || DIST="$DIST-aj"
    M="/work/$DIST/melt"
    [ -f "$M/stamp.json" ] || { echo "BOOT_FAILED: $M/stamp.json missing (run scripts/rq/build_melt.py 25_Artemis_3)" >&2; exit 1; }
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
export JAVA_TOOL_OPTIONS="-XX:+IgnoreUnrecognizedVMOptions -XX:ActiveProcessorCount=4"
B="$STATE_DIR/broker"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
# create the instance with the distribution CLI of the leg (the CLI jars are not woven); the profile then points ARTEMIS_HOME at this leg
"/work/$DIST/bin/artemis" create "$B" --user admin --password admin --allow-anonymous --host 0.0.0.0 --no-web --no-autotune --silent >> "$BOOT_LOG" 2>&1 \
  || { echo "BOOT_FAILED: artemis create" >&2; tail -5 "$BOOT_LOG" >&2; exit 1; }
# shipped broker heap (-Xms512M -Xmx2G of etc/artemis.profile) is kept (MELT_bench 7d37b1f, user decision 2026-12-10, option A)
if [ ${#MELT_FLAGS[@]} -gt 0 ]; then
  printf 'JAVA_ARGS="$JAVA_ARGS %s"\n' "${MELT_FLAGS[*]}" >> "$B/etc/artemis.profile"
fi
mkdir -p "$B/log"
# client instance of the pristine distribution: small heap, own log directory (the `artemis producer` JVMs must not write the broker's files)
CI="$STATE_DIR/client"
"/work/apache-artemis-2.18.0/bin/artemis" create "$CI" --user admin --password admin --allow-anonymous --host 127.0.0.1 --no-web --no-autotune --silent >> "$BOOT_LOG" 2>&1 \
  || { echo "BOOT_FAILED: artemis create (client instance)" >&2; exit 1; }
sed -i 's/ -Xms[0-9A-Za-z]*//; s/ -Xmx[0-9A-Za-z]*//' "$CI/etc/artemis.profile"
printf 'JAVA_ARGS="$JAVA_ARGS -Xmx256m -XX:ActiveProcessorCount=2"\n' >> "$CI/etc/artemis.profile"
( ulimit -n "$FD_LIMIT"; exec setsid "$B/bin/artemis" run ) < /dev/null >> "$BOOT_LOG" 2>&1 &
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
