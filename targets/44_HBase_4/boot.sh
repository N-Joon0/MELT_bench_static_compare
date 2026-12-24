#!/bin/bash
# 44_HBase_4 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache HBase 2.5.2 (HBASE-27547): HRegion.warmupHRegion opens the store files of the region and never closes them, so every region move (the master sends the warmup RPC to the destination
# server first) leaves one store file open in the destination RegionServer. Pseudo-distributed in one container on the local file system: HBase's own ZooKeeper (localhost:2181), one Master and
# TWO RegionServers (RS1 16020/16030 with conf /work/run/conf1, RS2 16021/16031 with conf /work/run/conf2), because a warmup runs on the destination of a move. hbase.wal.provider=filesystem,
# hbase.unsafe.stream.capability.enforce=false (local file system). Both RegionServers are target processes (process_match matches both); the fds of both are counted. Shipped heap (no -Xmx).
# State (/work/run) is wiped at every boot; prepare.sh creates table t1. BASELINE ONLY for now: aj / rm legs are added when the MELT side is built.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=hbase-2.5.2-hadoop3
HB=/work/$DIST
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/org.apache.hadoop.hbase/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.hadoop.hbase/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run/conf1 /work/run/conf2 /work/run/pids /work/run/data /work/tmp "$LOG_DIR/hbase"
mkconf() { # N RS_PORT INFO_PORT
  local C=/work/run/conf$1
  cp "$HB/conf/log4j2.properties" $C/ 2>/dev/null; cp "$HB/conf/log4j.properties" $C/ 2>/dev/null
  cat > $C/hbase-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>hbase.cluster.distributed</name><value>true</value></property>
  <property><name>hbase.zookeeper.quorum</name><value>localhost</value></property>
  <property><name>hbase.zookeeper.property.dataDir</name><value>/work/run/data/zk</value></property>
  <property><name>hbase.rootdir</name><value>file:///work/run/data/hbase</value></property>
  <property><name>hbase.tmp.dir</name><value>/work/run/data/hbasetmp$1</value></property>
  <property><name>hbase.wal.provider</name><value>filesystem</value></property>
  <property><name>hbase.unsafe.stream.capability.enforce</name><value>false</value></property>
  <property><name>hbase.master.hostname</name><value>localhost</value></property>
  <property><name>hbase.regionserver.hostname</name><value>localhost</value></property>
  <property><name>hbase.regionserver.port</name><value>$2</value></property>
  <property><name>hbase.regionserver.info.port</name><value>$3</value></property>
</configuration>
EOC
  cat > $C/hbase-env.sh <<EOC
export JAVA_HOME=$JAVA_HOME
export HBASE_MANAGES_ZK=true
export HBASE_PID_DIR=/work/run/pids
export HBASE_LOG_DIR=$LOG_DIR/hbase
EOC
}
mkconf 1 16020 16030
mkconf 2 16021 16031
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (netty timerfd_create() failed: Too many open files, failed to create a child event loop); results/boot_noapc_2026-12-08/44_HBase_4_base.json.
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
export HBASE_HOME="$HB"
( ulimit -n "$FD_LIMIT"; export HBASE_CONF_DIR=/work/run/conf1 HBASE_IDENT_STRING=melt; "$HB/bin/hbase-daemon.sh" start zookeeper; "$HB/bin/hbase-daemon.sh" start master )
for i in $(seq 1 90); do (exec 3<>/dev/tcp/127.0.0.1/16010) 2>/dev/null && break; sleep 1; done
( ulimit -n "$FD_LIMIT"; export HBASE_CONF_DIR=/work/run/conf1 HBASE_IDENT_STRING=melt1; "$HB/bin/hbase-daemon.sh" start regionserver )
( ulimit -n "$FD_LIMIT"; export HBASE_CONF_DIR=/work/run/conf2 HBASE_IDENT_STRING=melt2; "$HB/bin/hbase-daemon.sh" start regionserver )
BOOT_OK="no"
for i in $(seq 1 180); do
  if (exec 3<>/dev/tcp/127.0.0.1/16030) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/16031) 2>/dev/null && grep -q "Master has completed initialization" "$LOG_DIR"/hbase/hbase-melt-master-*.log 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/regionserver.HRegionServer/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; ls "$LOG_DIR/hbase" >&2; tail -8 "$LOG_DIR"/hbase/hbase-melt1-regionserver-*.out >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/hbase"
