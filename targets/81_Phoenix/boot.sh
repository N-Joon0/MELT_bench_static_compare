#!/bin/bash
# 81_Phoenix boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache HBase 1.4.8 standalone (HMaster + RegionServer + ZooKeeper in one JVM, local file system rootdir /work/hbase-data) with the Phoenix 4.14.1 server jar in lib/ (PHOENIX-5126:
# LocalTable.getCurrentRowState of the index coprocessor leaves the RegionScanner open when scanner.next throws, so the store files it references cannot be archived/closed).
# Trigger = Trig81.java (driver/): corrupt the 2nd data block of the live T2 store file, indexed upsert (IOException in scanner.next), restore the block, upsert, flush, major compact.
# BASELINE ONLY for now. Shipped launcher heap (bin/hbase default), hbase-env.sh as in the survey (CMS flag, JDK 11 ignores the unknown options via IgnoreUnrecognizedVMOptions). State is wiped at every boot.
# Health = ZooKeeper port 2181 (standalone mode binds the master info port at random). Boot test without ActiveProcessorCount first (rule 2026-12-08).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=/work/hbase-1.4.8
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
for _p in $(ps -eo pid,args | awk '/org.apache.hadoop.hbase.master.HMaster/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.hadoop.hbase.master.HMaster/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1
rm -rf /work/hbase-data /work/zk /work/tmp /work/pids /work/logs /work/conf /work/trig.lock
mkdir -p /work/tmp /work/pids /work/logs "$LOG_DIR"
cp -r /scenario/driver/conf /work/conf
export HBASE_CONF_DIR=/work/conf HBASE_PID_DIR=/work/pids HBASE_LOG_DIR=/work/logs
export JAVA_TOOL_OPTIONS=" -XX:+IgnoreUnrecognizedVMOptions -Djava.io.tmpdir=/work/tmp"
BOOT_LOG="$LOG_DIR/boot_${MODE}_$(date +%s).log"
( cd "$DIST" && ulimit -n "$FD_LIMIT" && bin/hbase-daemon.sh start master ) < /dev/null >> "$BOOT_LOG" 2>&1
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/2181) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.hadoop.hbase.master.HMaster/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" /work/logs/*.out >&2; exit 1; fi
sleep 3
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
