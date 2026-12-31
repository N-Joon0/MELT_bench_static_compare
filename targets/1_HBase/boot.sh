#!/bin/bash
# 1_HBase boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache HBase 2.4.0 (HBASE-25287): HFileInfo.initMetaAndIndex does not unbuffer() the stream after the first read, so every HFile reader the RegionServer opens (one per flush) keeps its
# DFSInputStream and so a TCP connection to the DataNode (port 9866, CLOSE_WAIT) open.
# Distributed mode, as in the survey: HDFS (Hadoop 3.3.0 NameNode + DataNode, pristine tree base/hadoop-3.3.0) and HBase's own ZooKeeper, Master and RegionServer. ONLY the RegionServer is
# the leaking JVM and gets the leg of the mode (woven jars, RM agent via HBASE_REGIONSERVER_OPTS); NameNode, DataNode, ZooKeeper and Master run from the pristine tree. All JVMs get the
# fd limit of the leg; only the RegionServer writes EMFILE notes. hbase.wal.provider=filesystem (AsyncFSWAL does not work with the bundled Hadoop 2.10 client against a 3.3.0 server).
# Master and RegionServer host name = the network alias of the container, so that the HBase client of the generator (another container) can reach them; the client names ZooKeeper by the
# alias too, while the server side quorum is the container's own host name (HQuorumPeer refuses to start when its own host name is not in the quorum list).
# Fresh HDFS (formatted) and fresh HBase state at every boot. Heap: shipped defaults (no flag of ours).
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
HBASE_P=/work/hbase-2.4.0
HADOOP=/work/hadoop-3.3.0
DIST=hbase-2.4.0
ALIAS=1-HBase-base
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
ALIAS="${NET_ALIAS:-$ALIAS}"      # an isolated run (MELT_INSTANCE, hi role) has its own network alias; the fixed name does not resolve there

# processes of an earlier boot may still run in this container: stop all and wait until they are gone
for _p in $(ps -eo pid,args | awk '/org.apache.hadoop.(hbase|hdfs)/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.hadoop.(hbase|hdfs)/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run/hadoop-conf /work/run/hbase-conf /work/run/pids /work/run/data /work/tmp "$LOG_DIR/hdfs" "$LOG_DIR/hbase"
cat > /work/run/hadoop-conf/core-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>fs.defaultFS</name><value>hdfs://localhost:9000</value></property>
  <property><name>hadoop.tmp.dir</name><value>/work/run/data/hadooptmp</value></property>
</configuration>
EOC
cat > /work/run/hadoop-conf/hdfs-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>dfs.replication</name><value>1</value></property>
  <property><name>dfs.namenode.name.dir</name><value>file:///work/run/data/nn</value></property>
  <property><name>dfs.datanode.data.dir</name><value>file:///work/run/data/dn</value></property>
  <property><name>dfs.permissions.enabled</name><value>false</value></property>
</configuration>
EOC
cp "$HBASE_P/conf/log4j.properties" /work/run/hbase-conf/
cat > /work/run/hbase-conf/hbase-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>hbase.rootdir</name><value>hdfs://localhost:9000/hbase</value></property>
  <property><name>hbase.cluster.distributed</name><value>true</value></property>
  <property><name>hbase.zookeeper.quorum</name><value>$(hostname)</value></property>
  <property><name>hbase.zookeeper.property.dataDir</name><value>/work/run/data/zk</value></property>
  <property><name>hbase.tmp.dir</name><value>/work/run/data/hbasetmp</value></property>
  <property><name>hbase.wal.provider</name><value>filesystem</value></property>
  <property><name>hbase.master.hostname</name><value>$ALIAS</value></property>
  <property><name>hbase.regionserver.hostname</name><value>$ALIAS</value></property>
</configuration>
EOC
cat > /work/run/hbase-conf/hbase-env.sh <<EOC
export JAVA_HOME=$JAVA_HOME
export HBASE_MANAGES_ZK=true
export HBASE_PID_DIR=/work/run/pids
export HBASE_LOG_DIR=$LOG_DIR/hbase
EOC
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (netty eventfd() failed: Too many open files, failed to create a child event loop (master, regionserver, datanode)); results/boot_noapc_2026-12-08/1_HBase_base.json.
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
export HADOOP_HOME="$HADOOP" HADOOP_CONF_DIR=/work/run/hadoop-conf HADOOP_PID_DIR=/work/run/pids HADOOP_LOG_DIR="$LOG_DIR/hdfs" HADOOP_IDENT_STRING=melt HDFS_NAMENODE_USER=root HDFS_DATANODE_USER=root
"$HADOOP/bin/hdfs" namenode -format -force -nonInteractive > "$LOG_DIR/hdfs/format.out" 2>&1 || { echo "BOOT_FAILED: namenode -format" >&2; tail -5 "$LOG_DIR/hdfs/format.out" >&2; exit 1; }
# the daemon scripts start the JVM from this shell: the fd limit set here is inherited; EMFILE notes only for the RegionServer
( ulimit -n "$FD_LIMIT"; unset EMFILE_NOTE_FILE; "$HADOOP/bin/hdfs" --daemon start namenode; "$HADOOP/bin/hdfs" --daemon start datanode )
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/9000) 2>/dev/null && break; sleep 1; done
"$HADOOP/bin/hdfs" dfsadmin -safemode wait > "$LOG_DIR/hdfs/safemode.out" 2>&1
export HBASE_CONF_DIR=/work/run/hbase-conf HBASE_IDENT_STRING=melt
( ulimit -n "$FD_LIMIT"; unset EMFILE_NOTE_FILE; export HBASE_HOME="$HBASE_P"; "$HBASE_P/bin/hbase-daemon.sh" start zookeeper; "$HBASE_P/bin/hbase-daemon.sh" start master )
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/16010) 2>/dev/null && break; sleep 1; done
( ulimit -n "$FD_LIMIT"; export HBASE_HOME="/work/$DIST" HBASE_REGIONSERVER_OPTS="${OPTS[*]}"; "/work/$DIST/bin/hbase-daemon.sh" start regionserver )
BOOT_OK="no"
for i in $(seq 1 120); do
  (exec 3<>/dev/tcp/127.0.0.1/16030) 2>/dev/null && grep -q "Master has completed initialization" "$LOG_DIR"/hbase/hbase-melt-master-*.log 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/regionserver.HRegionServer/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$LOG_DIR"/hbase/hbase-melt-regionserver-*.out >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/hbase"
