#!/bin/bash
# 38_HBase_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache HBase 2.6.0 (WALEntryStream, replication): a replication poll that reached EOF of the WAL being written does reset + open and leaks the old reader. Two standalone clusters (master and
# RegionServer in one JVM, embedded ZooKeeper) from the same tarball in one container, local file:// root dirs: cluster A (source) conf /work/confA zk 2181, ports 16000/16010/16020/16030,
# rootdir file:///work/dataA/hbase; cluster B (peer) conf /work/confB zk 2182, ports 17000/17010/17020/17030, rootdir file:///work/dataB/hbase; both hbase.wal.provider=filesystem,
# hbase.unsafe.stream.capability.enforce=false, hbase.master.hostname and hbase.regionserver.hostname=localhost. Shipped heap (no -Xmx). State (/work/dataA, /work/dataB) is wiped at every boot;
# prepare.sh creates table t1 (scope 1) on both clusters and the peer. BASELINE ONLY for now: aj / rm legs are added when the MELT side is built.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=hbase-2.6.0-hadoop3
HB=/work/$DIST
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/org.apache.hadoop.hbase/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.hadoop.hbase/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/confA /work/confB /work/dataA /work/dataB /work/run /work/tmp
mkdir -p /work/confA /work/confB /work/dataA /work/dataB /work/run/pids /work/tmp "$LOG_DIR/hbaseA" "$LOG_DIR/hbaseB"
mkconf() { # X ZKPORT MASTER MINFO RS RINFO
  local C=/work/conf$1 D=/work/data$1
  cp "$HB/conf/log4j2.properties" $C/ 2>/dev/null; cp "$HB/conf/log4j2-hbtop.properties" $C/ 2>/dev/null
  cat > $C/hbase-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>hbase.cluster.distributed</name><value>false</value></property>
  <property><name>hbase.rootdir</name><value>file://$D/hbase</value></property>
  <property><name>hbase.tmp.dir</name><value>$D/tmp</value></property>
  <property><name>hbase.zookeeper.property.dataDir</name><value>$D/zk</value></property>
  <property><name>hbase.zookeeper.property.clientPort</name><value>$2</value></property>
  <property><name>hbase.zookeeper.quorum</name><value>localhost</value></property>
  <property><name>hbase.wal.provider</name><value>filesystem</value></property>
  <property><name>hbase.unsafe.stream.capability.enforce</name><value>false</value></property>
  <property><name>hbase.master.hostname</name><value>localhost</value></property>
  <property><name>hbase.regionserver.hostname</name><value>localhost</value></property>
  <property><name>hbase.master.port</name><value>$3</value></property>
  <property><name>hbase.master.info.port</name><value>$4</value></property>
  <property><name>hbase.regionserver.port</name><value>$5</value></property>
  <property><name>hbase.regionserver.info.port</name><value>$6</value></property>
</configuration>
EOC
  cat > $C/hbase-env.sh <<EOC
export JAVA_HOME=$JAVA_HOME
export HBASE_MANAGES_ZK=false
export HBASE_PID_DIR=/work/run/pids
export HBASE_LOG_DIR=$LOG_DIR/hbase$1
EOC
}
mkconf A 2181 16000 16010 16020 16030
mkconf B 2182 17000 17010 17020 17030
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (netty epoll_create1() failed: Too many open files, failed to create a child event loop in the master/RegionServer JVM).
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
export HBASE_HOME="$HB"
( ulimit -n "$FD_LIMIT"; export HBASE_CONF_DIR=/work/confA HBASE_IDENT_STRING=meltA; "$HB/bin/hbase-daemon.sh" start master )
( ulimit -n "$FD_LIMIT"; export HBASE_CONF_DIR=/work/confB HBASE_IDENT_STRING=meltB; "$HB/bin/hbase-daemon.sh" start master )
BOOT_OK="no"
for i in $(seq 1 180); do
  if (exec 3<>/dev/tcp/127.0.0.1/16030) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/17030) 2>/dev/null && grep -q "Master has completed initialization" "$LOG_DIR"/hbaseA/hbase-meltA-master-*.log "$LOG_DIR"/hbaseB/hbase-meltB-master-*.log 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.hadoop.hbase.master.HMaster/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; ls "$LOG_DIR/hbaseA" "$LOG_DIR/hbaseB" >&2; tail -8 "$LOG_DIR"/hbaseA/hbase-meltA-master-*.out >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/hbaseA"
