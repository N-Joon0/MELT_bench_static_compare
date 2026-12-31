#!/bin/bash
# 26_Hadoop_4 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Hadoop 3.3.0 (HDFS striped block checksum, lead R05-05): BlockChecksumHelper.BlockGroupNonStripedChecksumComputer.recalculateChecksum rebuilds the checksum of a missing internal
# block of an erasure-coded block group; the readers it opens (StripedBlockReader.newConnectedPeer, 2 sockets per call) are not closed on the reconstruction path, so every
# `hdfs dfs -checksum` of such a file leaks 2 sockets (CLOSE_WAIT) on the DataNode that is asked for the checksum.
# The cluster is the second system: one NameNode and three DataNodes in this container (pristine tree for NameNode, DataNode 2 and 3; one conf dir each, generated below under /work/run),
# hdfs://127.0.0.1:9000, DataNodes on 127.0.0.1:50011..50013, replication 1, heartbeat 1 s and recheck 2 s (a stopped DataNode is declared dead after about 14 s). ONLY DataNode 1 is the leaking
# JVM: it alone gets the leg of the mode (woven jars, RM agent) and the marker -Dmelt.node=dn1 (process_match). All JVMs run with the fd limit of the leg; NameNode and DataNodes 2 and 3 do not
# write EMFILE notes (EMFILE_NOTE_FILE unset). Heap: shipped default. State is wiped and the NameNode formatted at every boot; prepare.sh writes the erasure-coded file so that DataNode 1 holds
# internal block 1, then stops the DataNode that holds internal block 0 (the one the checksum client skips; DataNode 1 is then the first live location and recalculates the missing block).
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
PRISTINE=/work/hadoop-3.3.0
DIST=hadoop-3.3.0
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# processes of an earlier boot may still run in this container: stop all and wait until they are gone
for _p in $(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run /work/tmp "$LOG_DIR/hdfs"
# one conf dir per node
mkconf() {  # <name> <extra hdfs-site properties>
  local d=/work/run/conf_$1; mkdir -p "$d"
  cp "$PRISTINE/etc/hadoop/log4j.properties" "$d/"
  cat > "$d/core-site.xml" <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>fs.defaultFS</name><value>hdfs://127.0.0.1:9000</value></property>
  <property><name>hadoop.tmp.dir</name><value>/work/tmp/hadoop-$1</value></property>
</configuration>
EOC
  cat > "$d/hdfs-site.xml" <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>dfs.replication</name><value>1</value></property>
  <property><name>dfs.namenode.name.dir</name><value>file:///work/run/data/nn</value></property>
  <property><name>dfs.namenode.http-address</name><value>127.0.0.1:9870</value></property>
  <property><name>dfs.client.read.shortcircuit</name><value>false</value></property>
  <property><name>dfs.namenode.rpc-bind-host</name><value>127.0.0.1</value></property>
  <property><name>dfs.namenode.heartbeat.recheck-interval</name><value>2000</value></property>
  <property><name>dfs.heartbeat.interval</name><value>1</value></property>
$2
</configuration>
EOC
}
mkconf nn ""
for i in 1 2 3; do
  mkconf dn$i "  <property><name>dfs.datanode.data.dir</name><value>file:///work/run/data/dn$i</value></property>
  <property><name>dfs.datanode.address</name><value>127.0.0.1:5001$i</value></property>
  <property><name>dfs.datanode.http.address</name><value>127.0.0.1:5007$((5+i))</value></property>
  <property><name>dfs.datanode.ipc.address</name><value>127.0.0.1:5002$i</value></property>
  <property><name>dfs.datanode.hostname</name><value>127.0.0.1</value></property>"
done
mkconf client ""

run_node() {  # <nn|dn1|dn2|dn3> <home> <extra java opts...>: foreground JVM in a new session with the fd limit; the home tree and options differ per node
  local n=$1 home=$2; shift 2
  local role=datanode; [ "$n" = nn ] && role=namenode
  ( cd /work/run; ulimit -n "$FD_LIMIT"
    [ "$n" = dn1 ] || unset EMFILE_NOTE_FILE
    mkdir -p "/work/run/pids/$n"
    export HADOOP_HOME="$home" HADOOP_CONF_DIR="/work/run/conf_$n" HADOOP_LOG_DIR="$LOG_DIR/hdfs/$n" HADOOP_ROOT_LOGGER=INFO,console HADOOP_PID_DIR="/work/run/pids/$n" HADOOP_IDENT_STRING="$n"
    export HDFS_NAMENODE_OPTS="$*" HDFS_DATANODE_OPTS="$*"
    exec setsid "$home/bin/hdfs" "$role" ) < /dev/null >> "$LOG_DIR/hdfs/$n.out" 2>&1 &
}
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (the three DataNodes exit with failed to create a child event loop (namenode idles at fd 1022)); results/boot_noapc_2026-12-08/26_Hadoop_4_base.json.
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
HADOOP_HOME="$PRISTINE" HADOOP_CONF_DIR=/work/run/conf_nn HADOOP_LOG_DIR="$LOG_DIR/hdfs/format" "$PRISTINE/bin/hdfs" namenode -format -force -nonInteractive > "$LOG_DIR/hdfs/format.out" 2>&1 || { echo "BOOT_FAILED: namenode -format" >&2; tail -5 "$LOG_DIR/hdfs/format.out" >&2; exit 1; }
run_node nn "$PRISTINE" -Dmelt.node=nn
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/9000) 2>/dev/null && break; sleep 1; done
run_node dn2 "$PRISTINE" -Dmelt.node=dn2
run_node dn3 "$PRISTINE" -Dmelt.node=dn3
run_node dn1 "/work/$DIST" -Dmelt.node=dn1 "${OPTS[@]}"
BOOT_OK="no"
for i in $(seq 1 90); do
  (exec 3<>/dev/tcp/127.0.0.1/50011) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/50012) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/50013) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/melt.node=dn1/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$LOG_DIR/hdfs/dn1.out" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/hdfs/dn1.out"
