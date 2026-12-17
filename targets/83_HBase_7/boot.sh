#!/bin/bash
# 83_HBase_7 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache HBase 0.94.3 standalone (HMaster + RegionServer + ZooKeeper in one JVM, local file system rootdir /work/hbase-data), HBASE-7515: Store.loadStoreFiles opens the store files in a thread pool
# and, when one of them throws (corrupt trailer), returns without closing the readers already opened. Trigger = Trig94.java (driver/): corrupt one store file, disable/enable the table, restore the file.
# BASELINE ONLY for now. Shipped heap (bin/hbase default -Xmx1000m, hbase-env.sh adds -XX:+UseConcMarkSweepGC). State is wiped at every boot. Boot test without ActiveProcessorCount first (rule 2026-12-08).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=/work/hbase-0.94.3
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
for _p in $(ps -eo pid,args | awk '/org.apache.hadoop.hbase.master.HMaster/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.hadoop.hbase.master.HMaster/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1
rm -rf /work/hbase-data /work/zk /work/tmp /work/pids /work/logs /work/conf /work/victim.good /work/victim.path
mkdir -p /work/tmp /work/pids /work/logs "$LOG_DIR"
cp -r /scenario/driver/conf /work/conf
export HBASE_CONF_DIR=/work/conf HBASE_PID_DIR=/work/pids HBASE_LOG_DIR=/work/logs
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
BOOT_LOG="$LOG_DIR/boot_${MODE}_$(date +%s).log"
( cd "$DIST" && ulimit -n "$FD_LIMIT" && bin/hbase-daemon.sh start master ) < /dev/null >> "$BOOT_LOG" 2>&1
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/60010) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.hadoop.hbase.master.HMaster/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" /work/logs/*.out >&2; exit 1; fi
sleep 3
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
