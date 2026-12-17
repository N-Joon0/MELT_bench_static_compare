#!/bin/bash
# 13_ActiveMQ boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache ActiveMQ 5.4.1, KahaDB (AMQ-3007): a SECOND broker (slave, port 61617) on the KahaDB directory of a running master (61616) retries the file lock every 10 s.
# LockFile.lock opens kahadb/lock and only closes it when tryLock() returns null; when tryLock() THROWS an IOException the file stays open (one fd per retry).
# A natural lock error needs a lock-failing file system (NFS ENOLCK); the container has none, so strace (cap SYS_PTRACE, scenario.json docker.cap_add) makes the
# F_SETLK on kahadb/lock of the slave fail with ENOLCK (simulated lock error, judgment call of the survey R02-27). The trigger itself is time (no client call).
# BASELINE ONLY. Shipped heap of bin/activemq (-Xms256M -Xmx256M) for both brokers. State (/work/data) is wiped at every boot. Booted without ActiveProcessorCount (rule 2026-12-08).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=/work/apache-activemq-5.4.1
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
for _p in $(ps -eo pid,args | awk '/activemq.home=/ && !/awk/ {print $1}') $(ps -eo pid,args | awk '/strace -f/ && /kahadb/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/activemq.home=/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1
rm -rf /work/data /work/conf /work/tmp
mkdir -p /work/data /work/conf /work/tmp "$LOG_DIR"
sed 's/@NAME@/master/; s/@PORT@/61616/' /scenario/driver/master.xml > /work/conf/master.xml
sed 's/@NAME@/slave/; s/@PORT@/61617/' /scenario/driver/master.xml > /work/conf/slave.xml
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( cd "$DIST" && ulimit -n "$FD_LIMIT" && exec setsid bin/activemq console xbean:file:/work/conf/master.xml ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/61616) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
[ "$BOOT_OK" = "yes" ] || { echo "BOOT_FAILED: master" >&2; tail -10 "$BOOT_LOG" >&2; exit 1; }
sleep 3
( cd "$DIST" && ulimit -n "$FD_LIMIT" && exec setsid bin/activemq console xbean:file:/work/conf/slave.xml ) < /dev/null >> "$LOG_DIR/boot_slave_${TS}.log" 2>&1 &
SLAVE_PID=""
for i in $(seq 1 60); do
  SLAVE_PID="$(ps -eo pid,args | awk '$2 ~ /\/java$/ && /slave.xml/ && /activemq.home=/ {print $1}' | head -1)"
  [ -n "$SLAVE_PID" ] && break
  sleep 1
done
[ -n "$SLAVE_PID" ] || { echo "BOOT_FAILED: no slave pid" >&2; exit 1; }
# wait until the slave is in the lock loop (log line "is locked... waiting")
for i in $(seq 1 90); do
  grep -q "waiting" "$LOG_DIR/boot_slave_${TS}.log" 2>/dev/null && break
  sleep 1
done
# fault injection on the slave: every F_SETLK on kahadb/lock fails with ENOLCK
setsid nohup strace -f -qq -p "$SLAVE_PID" -P /work/data/kahadb/lock -e trace=fcntl -e inject=fcntl:error=ENOLCK -o "$LOG_DIR/strace_slave_${TS}.log" < /dev/null > /dev/null 2>&1 &
sleep 2
SERVER_PID="$(ps -eo pid,args | awk '/master.xml/ && /activemq.home=/ && !/awk/ {print $1}' | head -1)"
[ -n "$SERVER_PID" ] || { echo "BOOT_FAILED: no master pid" >&2; exit 1; }
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
