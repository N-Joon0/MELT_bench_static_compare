#!/bin/bash
# 45_Hadoop_7 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Hadoop 3.5.0 pseudo-distributed HDFS (NameNode + DataNode, JDK 17 because the 3.5.0 classes are Java 17), HDFS-17978: DataNode.requestShortCircuitFdsForRead opens the block file, then
# getMetaDataInputStream throws FileNotFoundException when the .meta file is missing and the block fd stays open. Short-circuit read is on (dfs.client.read.shortcircuit, domain socket
# /work/run/dn_socket). Config copy in /work/run/conf (etc/hadoop of the tree untouched). The NameNode is not a target process: the DataNode is the process whose fds are counted.
# Shipped heap (no -Xmx). BASELINE ONLY for now: aj / rm legs are added when the MELT side is built. State (/work/run) is wiped at every boot.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-17-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=hadoop-3.5.0
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/org.apache.hadoop.hdfs.server/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.hadoop.hdfs.server/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run/conf /work/run/data /work/tmp "$LOG_DIR/nn" "$LOG_DIR/dn"
C=/work/run/conf
cp -r "/work/$DIST/etc/hadoop/." $C/
cat > $C/core-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>fs.defaultFS</name><value>hdfs://localhost:9000</value></property>
  <property><name>hadoop.tmp.dir</name><value>/work/tmp/hadoop</value></property>
</configuration>
EOC
cat > $C/hdfs-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>dfs.replication</name><value>1</value></property>
  <property><name>dfs.namenode.name.dir</name><value>file:///work/run/data/nn</value></property>
  <property><name>dfs.datanode.data.dir</name><value>file:///work/run/data/dn</value></property>
  <property><name>dfs.client.read.shortcircuit</name><value>true</value></property>
  <property><name>dfs.domain.socket.path</name><value>/work/run/dn_socket</value></property>
  <property><name>dfs.datanode.directoryscan.interval</name><value>-1</value></property>
</configuration>
EOC
# dfs.datanode.directoryscan.interval=-1 (from MELT_bench 2026-12-18): the DirectoryScanner (default every 6 h, first scan at a random offset) finds the deliberately
# missing meta file, sets the block genstamp to 0 and marks it corrupt; afterwards every read fails and the leak path is not reached (hit runs at 110 s .. 16 min).
export HADOOP_HOME="/work/$DIST" HADOOP_CONF_DIR=$C HADOOP_ROOT_LOGGER=INFO,console
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (DataNode exits: failed to create a child event loop, Too many open files); results/boot_noapc_2026-12-08/45_Hadoop_7_base.json.
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
export HADOOP_LOG_DIR="$LOG_DIR/nn"
"/work/$DIST/bin/hdfs" namenode -format -force -nonInteractive > "$LOG_DIR/nn/format.out" 2>&1 || { echo "BOOT_FAILED: namenode -format" >&2; tail -5 "$LOG_DIR/nn/format.out" >&2; exit 1; }
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT" && exec setsid "/work/$DIST/bin/hdfs" namenode ) < /dev/null > "$LOG_DIR/nn/namenode.out" 2>&1 &
for i in $(seq 1 90); do (exec 3<>/dev/tcp/127.0.0.1/9000) 2>/dev/null && break; sleep 1; done
export HADOOP_LOG_DIR="$LOG_DIR/dn"
( ulimit -n "$FD_LIMIT" && exec setsid "/work/$DIST/bin/hdfs" datanode ) < /dev/null > "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/9867) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.hadoop.hdfs.server.datanode.DataNode/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" >&2; tail -5 "$LOG_DIR/nn/namenode.out" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
