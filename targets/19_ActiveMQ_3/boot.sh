#!/bin/bash
# 19_ActiveMQ_3 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache ActiveMQ 5.2.0, journaledJDBC persistence (shipped Derby): a SECOND broker (slave, port 61617) on the data directory of a running master (61616) polls the locked
# journal every 10 s; each failed attempt (ControlFile.lock throws JournalLockedException) leaves one fd of the control file open. No client call is needed: the trigger is time.
# BASELINE ONLY for now. Shipped heap of bin/activemq (-Xmx512M) for both brokers. State (/work/data) is wiped at every boot. Boot test without ActiveProcessorCount first (rule 2026-12-08).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=/work/apache-activemq-5.2.0
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
for _p in $(ps -eo pid,args | awk '/activemq.home=/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/activemq.home=/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1
rm -rf /work/data /work/conf /work/tmp
mkdir -p /work/data /work/conf /work/tmp "$LOG_DIR"
sed 's/@NAME@/master/; s/@PORT@/61616/' /scenario/driver/master.xml > /work/conf/master.xml
sed 's/@NAME@/slave/; s/@PORT@/61617/' /scenario/driver/master.xml > /work/conf/slave.xml
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( cd "$DIST" && ulimit -n "$FD_LIMIT" && exec setsid bin/activemq xbean:file:/work/conf/master.xml ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/61616) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
[ "$BOOT_OK" = "yes" ] || { echo "BOOT_FAILED: master" >&2; tail -10 "$BOOT_LOG" >&2; exit 1; }
sleep 3
( cd "$DIST" && ulimit -n "$FD_LIMIT" && exec setsid bin/activemq xbean:file:/work/conf/slave.xml ) < /dev/null >> "$LOG_DIR/boot_slave_${TS}.log" 2>&1 &
for i in $(seq 1 60); do
  [ -n "$(ps -eo pid,args | awk '/slave.xml/ && /activemq.home=/ && !/awk/ {print $1}')" ] && break
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/master.xml/ && /activemq.home=/ && !/awk/ {print $1}' | head -1)"
[ -n "$SERVER_PID" ] || { echo "BOOT_FAILED: no master pid" >&2; exit 1; }
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
