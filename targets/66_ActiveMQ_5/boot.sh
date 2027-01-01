#!/bin/bash
# 66_ActiveMQ_5 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache ActiveMQ 5.3.0 on JDK 11 with the stomp+nio connector on 61613 (fetch.sh). 5.3.0 has no `start` command: bin/activemq runs the broker in the foreground; ACTIVEMQ_OPTS is replaced as a whole (shipped line
# plus the temp dir): -Xmx512M (shipped heap), UseDedicatedTaskRunner, logging.properties, and for the legs the woven-jar / RM options. Data dir (kahadb) wiped at every boot.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-activemq-5.3.0
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# a broker of an earlier boot may still run in this container: stop it and wait until it is gone
for _p in $(ps -eo pid,args | awk '/melt.node=amq/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/melt.node=amq/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

H="/work/$DIST"
rm -rf "$H/data"/* /work/tmp
mkdir -p /work/tmp "$LOG_DIR"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
export ACTIVEMQ_HOME="$H" ACTIVEMQ_BASE="$H"
export ACTIVEMQ_OPTS="-Xmx512M -Djava.io.tmpdir=/work/tmp -Dorg.apache.activemq.UseDedicatedTaskRunner=true -Djava.util.logging.config.file=logging.properties -Dmelt.node=amq ${OPTS[*]}"
( ulimit -n "$FD_LIMIT"; cd "$H" && exec setsid bash bin/activemq ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  (exec 3<>/dev/tcp/127.0.0.1/61613) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/melt.node=amq/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -12 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
