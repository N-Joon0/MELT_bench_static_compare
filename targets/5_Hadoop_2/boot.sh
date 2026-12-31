#!/bin/bash
# 5_Hadoop_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Hadoop 3.0.0 (HDFS-13039, lead R01-21): StripedBlockReader.createBlockReader (DataNode erasure-coding reconstruction) connects a Peer to a source DataNode and then
# calls BlockReaderRemote.newBlockReader; when the source answers the read request with an error, the IOException is caught, logged ("Exception while creating remote block
# reader, datanode ...") and null is returned, but the connected Peer is never closed: one socket (CLOSE_WAIT to the source DataNode) per failed source read on the
# reconstruction TARGET DataNode. Fixed in 3.0.1 / 3.1.0 (IOUtils.closeStream(peer) in the catch).
# Setup (second system = the same distribution): one NameNode and four DataNodes in this container, one conf dir each under /work/run, hdfs://127.0.0.1:9000, DataNodes on
# 127.0.0.1:50011..50014. NameNode and DataNodes 1-3 run the pristine tree; ONLY DataNode 4 is the leaking JVM: it alone gets the leg of the mode (woven jars, RM agent),
# the marker -Dmelt.node=dn4 (process_match) and EMFILE notes (EMFILE_NOTE_FILE is unset for the others). All JVMs run with the fd limit of the leg.
# Order matters: NameNode, DataNodes 1-3, then NGROUPS erasure-coded files (policy XOR-2-1-1024k on /ec, 2 MiB each = one full stripe = one block group with 3 internal
# blocks of 1 MiB) are written while only DataNodes 1-3 are alive, so every block group sits on exactly DataNodes 1, 2 and 3; then DataNode 4 starts empty. prepare.sh
# then sets the fault once (see there): DataNode 4 is the only DataNode without an internal block of any group, so the NameNode sends EVERY reconstruction to it.
# State is wiped and the NameNode formatted at every boot (about 3 GB of block files under /work/run/data).
# Deviations from shipped defaults (all JVMs) and why:
#  - dfs.heartbeat.interval=1 (shipped 3 s), dfs.namenode.heartbeat.recheck-interval=2000 (shipped 300000 ms): a killed DataNode is declared dead after about 14 s instead of
#    10.5 min, and the target DataNode fetches reconstruction commands every second (same two settings as 26_Hadoop_4 and 71_Hadoop_15). The pending-reconstruction timeout
#    (dfs.namenode.reconstruction.pending.timeout-sec 300) and the redundancy interval (3 s) stay shipped; the survey's dfs.namenode.replication.interval=1 is NOT used.
#  - dfs.replication=1 and dfs.client.read.shortcircuit=false, dfs.namenode.rpc-bind-host/datanode.hostname 127.0.0.1, own ports/dirs per node: single-container cluster (26).
#  - Heap and GC: shipped defaults (hadoop-env.sh sets no heap; no -Xmx/-Xmn of ours).
#  - -XX:ActiveProcessorCount=4 on the DataNodes only (boot fails without it; evidence at JAVA_TOOL_OPTIONS below).
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
NGROUPS=800
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
PRISTINE=/work/hadoop-3.0.0
DIST=hadoop-3.0.0
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# processes of an earlier boot may still run in this container: stop all and wait until they are gone
for _p in $(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run /work/tmp "$LOG_DIR/hdfs" "$LOG_DIR/old"
# the leaking DataNode logs to the top level of /logs (seen by tuned_leak.py --log-emfile, read from offset 0): keep the log of an earlier boot aside
[ -f "$LOG_DIR/dn4.log" ] && mv "$LOG_DIR/dn4.log" "$LOG_DIR/old/dn4.$(date +%Y%m%d_%H%M%S).log"
for _n in nn dn1 dn2 dn3; do [ -f "$LOG_DIR/hdfs/$_n.out" ] && mv "$LOG_DIR/hdfs/$_n.out" "$LOG_DIR/old/$_n.$(date +%Y%m%d_%H%M%S).out"; done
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
for i in 1 2 3 4; do
  mkconf dn$i "  <property><name>dfs.datanode.data.dir</name><value>file:///work/run/data/dn$i</value></property>
  <property><name>dfs.datanode.address</name><value>127.0.0.1:5001$i</value></property>
  <property><name>dfs.datanode.http.address</name><value>127.0.0.1:5007$((5+i))</value></property>
  <property><name>dfs.datanode.ipc.address</name><value>127.0.0.1:5002$i</value></property>
  <property><name>dfs.datanode.hostname</name><value>127.0.0.1</value></property>"
done
mkconf client ""

run_node() {  # <nn|dn1..dn4> <home> <extra java opts...>: foreground JVM in a new session with the fd limit; the home tree and options differ per node
  local n=$1 home=$2; shift 2
  local role=datanode; [ "$n" = nn ] && role=namenode
  local out="$LOG_DIR/hdfs/$n.out"; [ "$n" = dn4 ] && out="$LOG_DIR/dn4.log"
  ( cd /work/run; ulimit -n "$FD_LIMIT"
    [ "$n" = dn4 ] || unset EMFILE_NOTE_FILE
    mkdir -p "/work/run/pids/$n"
    export HADOOP_HOME="$home" HADOOP_CONF_DIR="/work/run/conf_$n" HADOOP_LOG_DIR="$LOG_DIR/hdfs/$n" HADOOP_ROOT_LOGGER=INFO,console HADOOP_PID_DIR="/work/run/pids/$n" HADOOP_IDENT_STRING="$n"
    export HDFS_NAMENODE_OPTS="$*" HDFS_DATANODE_OPTS="$*"
    [ "$role" = datanode ] && export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 $JAVA_TOOL_OPTIONS"
    exec setsid "$home/bin/hdfs" "$role" ) < /dev/null >> "$out" 2>&1 &
}
hc() {  # hdfs client command from the pristine tree (no fd limit of the leg needed, no EMFILE note)
  ( unset EMFILE_NOTE_FILE; HADOOP_HOME="$PRISTINE" HADOOP_CONF_DIR=/work/run/conf_client HADOOP_LOG_DIR="$LOG_DIR/hdfs/client" HADOOP_ROOT_LOGGER=WARN,console "$PRISTINE/bin/hdfs" "$@" )
}
wait_ports() {  # <port>...: wait (up to 120 s) until no socket other than TIME-WAIT holds one of the ports as its local port. The DataNode ports 5001x/5002x/5007x
  # lie inside the ephemeral range (32768-60999): a client or DataNode connection made earlier in this boot (e.g. the EC file put) can hold one, and the node then
  # exits with "BindException: Address already in use" (seen 2026-12-27 in 5_Hadoop_2 r5 at dn4 ipc port 50024).
  local _p _busy _w
  for _w in $(seq 1 120); do
    _busy=""; for _p in "$@"; do [ -n "$(ss -Htan "( sport = :$_p )" 2>/dev/null | grep -v TIME-WAIT)" ] && _busy="$_busy $_p"; done
    [ -z "$_busy" ] && return 0; sleep 1
  done
  echo "wait_ports: still busy after 120 s:$_busy" >&2; for _p in $_busy; do ss -Htanp "( sport = :$_p )" >&2; done; return 0
}
live_dns() { hc dfsadmin -report 2>/dev/null | awk '/Live datanodes/ {gsub(/[^0-9]/, "", $3); print $3}'; }
# ActiveProcessorCount=4 is NEEDED for the DataNodes only (added in run_node): boot test 2026-12-27 without it at nofile 1024 on the 512-CPU host: all DataNodes exit at
# start with "java.lang.IllegalStateException: failed to create a child event loop ... Caused by: io.netty.channel.ChannelException: failed to open a new selector"
# (DatanodeHttpServer netty pool sized by CPU count; evidence scratchpad sub_5_Hadoop_2/boot_noapc/dn1.out). The NameNode boots without it (288 fds idle) and
# runs without it; the hdfs client JVMs also run without it.
export JAVA_TOOL_OPTIONS="-Djava.io.tmpdir=/work/tmp"
( unset EMFILE_NOTE_FILE; HADOOP_HOME="$PRISTINE" HADOOP_CONF_DIR=/work/run/conf_nn HADOOP_LOG_DIR="$LOG_DIR/hdfs/format" "$PRISTINE/bin/hdfs" namenode -format -force -nonInteractive ) > "$LOG_DIR/hdfs/format.out" 2>&1 || { echo "BOOT_FAILED: namenode -format" >&2; tail -5 "$LOG_DIR/hdfs/format.out" >&2; exit 1; }
run_node nn "$PRISTINE" -Dmelt.node=nn
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/9000) 2>/dev/null && break; sleep 1; done
wait_ports 50011 50076 50021
run_node dn1 "$PRISTINE" -Dmelt.node=dn1
wait_ports 50012 50077 50022
run_node dn2 "$PRISTINE" -Dmelt.node=dn2
wait_ports 50013 50078 50023
run_node dn3 "$PRISTINE" -Dmelt.node=dn3
n=0
for i in $(seq 1 60); do n=$(live_dns); [ "${n:-0}" -ge 3 ] && break; sleep 2; done
[ "${n:-0}" -ge 3 ] || { echo "BOOT_FAILED: only ${n:-0} live DataNodes of dn1..dn3" >&2; for d in dn1 dn2 dn3; do tail -3 "$LOG_DIR/hdfs/$d.out" >&2; done; exit 1; }
# the block groups: written while only dn1..dn3 live, so each group has one internal block on each of them
hc dfs -mkdir -p /ec
hc ec -enablePolicy -policy XOR-2-1-1024k >> "$LOG_DIR/hdfs/client.out" 2>&1
hc ec -setPolicy -path /ec -policy XOR-2-1-1024k >> "$LOG_DIR/hdfs/client.out" 2>&1
mkdir -p /work/tmp/g
head -c 2097152 /dev/urandom > /work/tmp/g/f0
for k in $(seq 1 $((NGROUPS - 1))); do ln /work/tmp/g/f0 /work/tmp/g/f$k; done
hc dfs -put /work/tmp/g /ec/ >> "$LOG_DIR/hdfs/client.out" 2>&1 || { echo "BOOT_FAILED: put of $NGROUPS EC files" >&2; tail -5 "$LOG_DIR/hdfs/client.out" >&2; exit 1; }
rm -rf /work/tmp/g
nf=$(hc dfs -count /ec/g 2>/dev/null | awk '{print $2}')
[ "${nf:-0}" -eq "$NGROUPS" ] || { echo "BOOT_FAILED: /ec/g holds ${nf:-0} files, want $NGROUPS" >&2; exit 1; }
echo "wrote $NGROUPS EC files at $(date +%s)"
# the leaking DataNode last (empty)
wait_ports 50014 50079 50024
run_node dn4 "/work/$DIST" -Dmelt.node=dn4 "${OPTS[@]}"
BOOT_OK="no"
for i in $(seq 1 90); do
  (exec 3<>/dev/tcp/127.0.0.1/50014) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/melt.node=dn4/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$LOG_DIR/dn4.log" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/dn4.log"
