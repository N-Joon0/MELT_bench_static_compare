#!/bin/bash
# 85_Storm_4 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Storm 1.2.4 with storm-hdfs (STORM-2732): AbstractHdfsBolt.WritersMap.removeEldestEntry drops the eldest writer without closing it, so every tuple with a new partition key (writer
# key) beyond maxOpenFiles=10 leaves an HDFS DFSOutputStream whose DataStreamer thread keeps its DataNode connection (socket, epoll, 2 pipes) open: +4 fds per tuple in the worker JVM.
# Processes: HDFS 2.6.5 (NameNode + DataNode, pristine tree), Storm dev-zookeeper, nimbus, supervisor (pristine tree), and the worker JVM that the supervisor starts for the topology
# `hdfstopo` (own topology of the survey, topo/src/HdfsTopo.java; spout watches /work/trig, one tuple per file). ONLY the worker is the leaking JVM: the mode's flags (woven topology jar, RM agent)
# go into worker.childopts of storm.yaml, and the topology jar submitted to nimbus is the leg's woven jar (the submitting client JVM gets the aspect jars on its boot class path).
# Nimbus, supervisor, dev ZooKeeper and the worker run with the fd limit of the leg (the supervisor's workers inherit it), NameNode and DataNode with DEP_FD_LIMIT; only the worker writes EMFILE notes. Heap: shipped defaults.
# Fresh state at every boot: HDFS formatted, Storm local dir and dev ZooKeeper data wiped, topology submitted, 10 prefill tuples (keys pre1..pre10) fill the writer map. Trigger files are
# dropped into /work/trig (file adapter).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
# fd limit of the HDFS NameNode and DataNode (a dependency, not the leaking JVM). Every leaked HDFS output stream of the worker also costs the DataNode ~4 fds (socket, block file, .meta file, ...), so with
# the same limit 1024 the DataNode runs into EMFILE first (DataXceiver "Too many open files", pilot_85_Storm_4_k1_b) and the worker never gets there. DECISION PENDING (docs/S6_multiprocess_scenarios.md):
# until then the dependencies get a high limit; the leaking JVM keeps FD_LIMIT.
DEP_FD_LIMIT="${DEP_FD_LIMIT:-65535}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
HADOOP=/work/hadoop-2.6.5
STORM=/work/apache-storm-1.2.4
DIST=topo
WOPTS=()           # worker.childopts
CLIENT_BCP=""      # boot class path of the topology submitting client (woven classes need the aspectj runtime)
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
JAR="/work/$DIST/hdfstopo.jar"
[ "$MODE" = "baseline" ] && JAR=/work/topo/hdfstopo.jar

# processes of an earlier boot may still run in this container: stop all and wait until they are gone
for _p in $(ps -eo pid,args | awk '/(org.apache.hadoop.hdfs|org.apache.storm|org.apache.zookeeper)/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/(org.apache.hadoop.hdfs|org.apache.storm|org.apache.zookeeper)/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp /work/trig
mkdir -p /work/run/hconf /work/run/pids /work/run/data /work/run/storm-data /work/tmp /work/trig "$LOG_DIR/hdfs" "$LOG_DIR/storm"
chmod 777 /work/trig
cat > /work/run/hconf/core-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>fs.defaultFS</name><value>hdfs://127.0.0.1:9000</value></property>
  <property><name>hadoop.tmp.dir</name><value>/work/tmp/hadoop</value></property>
</configuration>
EOC
cat > /work/run/hconf/hdfs-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>dfs.replication</name><value>1</value></property>
  <property><name>dfs.namenode.name.dir</name><value>/work/run/data/nn</value></property>
  <property><name>dfs.datanode.data.dir</name><value>/work/run/data/dn</value></property>
</configuration>
EOC
cp "$HADOOP/etc/hadoop/log4j.properties" /work/run/hconf/
{
  echo 'storm.zookeeper.servers: ["127.0.0.1"]'
  echo 'nimbus.seeds: ["127.0.0.1"]'
  echo 'storm.local.dir: "/work/run/storm-data"'
  echo "storm.log.dir: \"$LOG_DIR/storm\""
  echo 'supervisor.slots.ports: [6700]'
  echo 'dev.zookeeper.path: "/work/run/storm-data/dev-zookeeper"'
  # Storm's default worker.childopts carry JDK 8 GC log flags (-XX:+PrintGCDateStamps) that JDK 11 rejects: the worker never starts. Replacement: the shipped heap (-Xmx768m) and the OOM dump flags only.
  echo "worker.childopts: \"-Xmx768m -XX:+HeapDumpOnOutOfMemoryError -XX:HeapDumpPath=artifacts/heapdump ${WOPTS[*]:-}\""
} > /work/run/storm.yaml
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
export HADOOP_CONF_DIR=/work/run/hconf HADOOP_LOG_DIR="$LOG_DIR/hdfs" HADOOP_PID_DIR=/work/run/pids HADOOP_IDENT_STRING=melt
"$HADOOP/bin/hdfs" namenode -format -force -nonInteractive > "$LOG_DIR/hdfs/format.out" 2>&1 || { echo "BOOT_FAILED: namenode -format" >&2; tail -5 "$LOG_DIR/hdfs/format.out" >&2; exit 1; }
# daemons start from this shell: the fd limit set here is inherited; the worker's EMFILE notes: the note variable stays set only for the supervisor (the workers inherit it), the others do not write
( ulimit -n "$DEP_FD_LIMIT"; unset EMFILE_NOTE_FILE; "$HADOOP/sbin/hadoop-daemon.sh" --config /work/run/hconf start namenode )
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/9000) 2>/dev/null && break; sleep 1; done
( ulimit -n "$DEP_FD_LIMIT"; unset EMFILE_NOTE_FILE; "$HADOOP/sbin/hadoop-daemon.sh" --config /work/run/hconf start datanode )
sleep 6
startd() {  # <dev-zookeeper|nimbus|supervisor>
  ( cd /work/run; ulimit -n "$FD_LIMIT"; [ "$1" = supervisor ] || unset EMFILE_NOTE_FILE
    export STORM_LOG_DIR="$LOG_DIR/storm"
    exec setsid python3 "$STORM/bin/storm.py" --config /work/run/storm.yaml "$1" ) < /dev/null > "$LOG_DIR/storm/$1.out" 2>&1 &
}
startd dev-zookeeper; sleep 6
startd nimbus; for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/6627) 2>/dev/null && break; sleep 1; done
startd supervisor; sleep 6
( cd /work/run; unset EMFILE_NOTE_FILE; export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp $CLIENT_BCP"
  python3 "$STORM/bin/storm.py" --config /work/run/storm.yaml jar "$JAR" HdfsTopo ) > "$LOG_DIR/storm/submit.out" 2>&1
grep -q "Finished submitting topology" "$LOG_DIR/storm/submit.out" || { echo "BOOT_FAILED: topology not submitted" >&2; tail -8 "$LOG_DIR/storm/submit.out" >&2; exit 1; }
# the worker JVM starts after nimbus has assigned the topology; 10 prefill tuples fill the writer map (maxOpenFiles 10)
BOOT_OK="no"
for i in $(seq 1 120); do
  W="$(ps -eo pid,args | awk '$3=="-server" && /-Dlogfile.name=worker.log/ && !/awk/ {print $1}' | head -1)"
  [ -n "$W" ] && { BOOT_OK="yes"; break; }
  sleep 1
done
if [ "$BOOT_OK" = "yes" ]; then
  sleep 8
  for k in $(seq 1 10); do echo x > /work/trig/pre$k; done
  for i in $(seq 1 60); do
    n=$("$HADOOP/bin/hdfs" --config /work/run/hconf dfs -ls /out 2>/dev/null | grep -c "/out/pre")
    [ "${n:-0}" -ge 10 ] && break
    sleep 2
  done
fi
SERVER_PID="$(ps -eo pid,args | awk '$3=="-server" && /-Dlogfile.name=worker.log/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$LOG_DIR/storm/supervisor.out" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/storm"
