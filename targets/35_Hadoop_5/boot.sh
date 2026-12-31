#!/bin/bash
# 35_Hadoop_5 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Hadoop 3.2.4, MapReduce JobHistory Server (JHS), aggregated logs in the IFile format: IndexedFileAggregatedLogsBlock.readContainerLog opens the aggregated log file in HDFS
# (FSDataInputStream fsin = fileContext.open(...)) and never closes it, so every view of the container log page /jobhistory/logs/... of the JHS leaves one socket to the DataNode (CLOSE_WAIT).
# The pseudo-distributed cluster is the second system: NameNode, DataNode, ResourceManager and NodeManager (pristine tree, one conf dir /work/run/conf shared by all nodes, one pid and log
# dir per node) and the JHS. ONLY the JHS is the leaking JVM: it alone gets the leg of the mode (woven jars, RM agent) and the marker -Dmelt.node=jhs (process_match); the other JVMs are
# started from the pristine tree with nofile DEP_FD_LIMIT (default 65535, user decision 2026-12-24) and do not write EMFILE notes. Heap: shipped default; JAVA_TOOL_OPTIONS=-XX:ActiveProcessorCount=4.
# State is wiped and the NameNode formatted at every boot; prepare.sh runs the pi job whose aggregated log the trigger views.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
DEP_FD_LIMIT="${DEP_FD_LIMIT:-65535}"
# 2026-12-24 (user decision, socket track S15): the dependency JVMs (NN/DN/RM/NM) no longer share the target limit. At nofile 1024 the DataNode hit its own EMFILE
# in 3 of 5 BASE runs of 35_Hadoop_5 (each unclosed JHS reader keeps a DataNode xceiver with about 4 fds), which made views fail with HTTP 200 and slowed the run.
# The JHS (leaking JVM) keeps the fd limit of the leg; only the dependencies get 65535, as in 85_Storm_4.
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
VER=3.2.4
PRISTINE=/work/hadoop-$VER
DIST=hadoop-$VER
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# processes of an earlier boot may still run in this container: stop all and wait until they are gone
for _p in $(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run /work/tmp "$LOG_DIR/hdfs"
C=/work/run/conf
mkdir -p $C
cp -r "$PRISTINE/etc/hadoop/." $C/
cat > $C/core-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>fs.defaultFS</name><value>hdfs://127.0.0.1:9000</value></property>
  <property><name>hadoop.tmp.dir</name><value>/work/tmp/hadoop</value></property>
</configuration>
EOC
cat > $C/hdfs-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>dfs.replication</name><value>1</value></property>
  <property><name>dfs.namenode.name.dir</name><value>file:///work/run/data/nn</value></property>
  <property><name>dfs.datanode.data.dir</name><value>file:///work/run/data/dn</value></property>
  <property><name>dfs.namenode.rpc-bind-host</name><value>127.0.0.1</value></property>
  <property><name>dfs.datanode.hostname</name><value>127.0.0.1</value></property>
  <property><name>dfs.client.read.shortcircuit</name><value>false</value></property>
</configuration>
EOC
cat > $C/yarn-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>yarn.resourcemanager.hostname</name><value>127.0.0.1</value></property>
  <property><name>yarn.nodemanager.aux-services</name><value>mapreduce_shuffle</value></property>
  <property><name>yarn.nodemanager.address</name><value>127.0.0.1:45454</value></property>
  <property><name>yarn.nodemanager.hostname</name><value>127.0.0.1</value></property>
  <property><name>yarn.nodemanager.resource.memory-mb</name><value>4096</value></property>
  <property><name>yarn.nodemanager.pmem-check-enabled</name><value>false</value></property>
  <property><name>yarn.nodemanager.vmem-check-enabled</name><value>false</value></property>
  <property><name>yarn.nodemanager.local-dirs</name><value>/work/run/data/nm-local</value></property>
  <property><name>yarn.nodemanager.log-dirs</name><value>/work/run/data/nm-logs</value></property>
  <property><name>yarn.nodemanager.env-whitelist</name><value>JAVA_HOME,HADOOP_COMMON_HOME,HADOOP_HDFS_HOME,HADOOP_CONF_DIR,HADOOP_YARN_HOME,HADOOP_MAPRED_HOME</value></property>
  <property><name>yarn.log-aggregation-enable</name><value>true</value></property>
  <property><name>yarn.log-aggregation.file-formats</name><value>IndexedFormat</value></property>
  <property><name>yarn.log-aggregation.file-controller.IndexedFormat.class</name><value>org.apache.hadoop.yarn.logaggregation.filecontroller.ifile.LogAggregationIndexedFileController</value></property>
  <property><name>yarn.log-aggregation.IndexedFormat.remote-app-log-dir</name><value>/tmp/logs-ifile</value></property>
  <property><name>yarn.log-aggregation.IndexedFormat.remote-app-log-dir-suffix</name><value>logs-ifile</value></property>
  <property><name>yarn.log.server.url</name><value>http://127.0.0.1:19888/jobhistory/logs</value></property>
</configuration>
EOC
cat > $C/mapred-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>mapreduce.framework.name</name><value>yarn</value></property>
  <property><name>yarn.app.mapreduce.am.env</name><value>HADOOP_MAPRED_HOME=$PRISTINE</value></property>
  <property><name>mapreduce.map.env</name><value>HADOOP_MAPRED_HOME=$PRISTINE</value></property>
  <property><name>mapreduce.reduce.env</name><value>HADOOP_MAPRED_HOME=$PRISTINE</value></property>
  <property><name>mapreduce.jobhistory.address</name><value>127.0.0.1:10020</value></property>
  <property><name>mapreduce.jobhistory.webapp.address</name><value>127.0.0.1:19888</value></property>
</configuration>
EOC

run_node() {  # <nn|dn|rm|nm|jhs> <home> <extra java opts...>: foreground JVM in a new session with the fd limit; the home tree and options differ per node
  local n=$1 home=$2; shift 2
  local cmd
  case "$n" in nn) cmd="hdfs namenode" ;; dn) cmd="hdfs datanode" ;; rm) cmd="yarn resourcemanager" ;; nm) cmd="yarn nodemanager" ;; jhs) cmd="mapred historyserver" ;; esac
  local lim=$DEP_FD_LIMIT; [ "$n" = jhs ] && lim=$FD_LIMIT
  ( cd /work/run; ulimit -n "$lim"
    [ "$n" = jhs ] || unset EMFILE_NOTE_FILE
    mkdir -p "/work/run/pids/$n"
    export HADOOP_HOME="$home" HADOOP_CONF_DIR="$C" HADOOP_LOG_DIR="$LOG_DIR/hdfs/$n" HADOOP_ROOT_LOGGER=INFO,console HADOOP_PID_DIR="/work/run/pids/$n" HADOOP_IDENT_STRING="$n"
    export HADOOP_OPTS="$*"
    exec setsid "$home/bin/${cmd%% *}" ${cmd#* } ) < /dev/null >> "$LOG_DIR/hdfs/$n.out" 2>&1 &
}
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (the DataNode exits with failed to create a child event loop); results/boot_noapc_2026-12-08/35_Hadoop_5_base.json.
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
HADOOP_HOME="$PRISTINE" HADOOP_CONF_DIR=$C HADOOP_LOG_DIR="$LOG_DIR/hdfs/format" "$PRISTINE/bin/hdfs" namenode -format -force -nonInteractive > "$LOG_DIR/hdfs/format.out" 2>&1 || { echo "BOOT_FAILED: namenode -format" >&2; tail -5 "$LOG_DIR/hdfs/format.out" >&2; exit 1; }
run_node nn "$PRISTINE" -Dmelt.node=nn
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/9000) 2>/dev/null && break; sleep 1; done
run_node dn "$PRISTINE" -Dmelt.node=dn
run_node rm "$PRISTINE" -Dmelt.node=rm
run_node nm "$PRISTINE" -Dmelt.node=nm
run_node jhs "/work/$DIST" -Dmelt.node=jhs "${OPTS[@]}"
BOOT_OK="no"
for i in $(seq 1 120); do
  (exec 3<>/dev/tcp/127.0.0.1/9866) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/8032) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/45454) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/19888) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/melt.node=jhs/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$LOG_DIR/hdfs/jhs.out" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/hdfs/jhs.out"
