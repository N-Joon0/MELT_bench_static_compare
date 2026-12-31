#!/bin/bash
# 71_Hadoop_15 prepare (once after the health check, inside the container): wait for 3 live DataNodes, enable the erasure coding policy XOR-2-1-1024k on /ec, write a 4 MB file, then kill
# DataNodes 2 and 3 so that only 1 of the 2 sources a block group needs is reachable (the fault of the upstream test testStripedChecksumReconCleanupOnInitFailure).
set -eu
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
export HADOOP_HOME=/work/hadoop-3.4.3 HADOOP_CONF_DIR=/work/run/conf_client HADOOP_LOG_DIR=/logs/hdfs/client HADOOP_ROOT_LOGGER=WARN,console
H=$HADOOP_HOME/bin/hdfs
for i in $(seq 1 60); do
  n=$($H dfsadmin -report 2>/dev/null | awk '/Live datanodes/ {gsub(/[^0-9]/, "", $3); print $3}')
  [ "${n:-0}" -ge 3 ] && break
  sleep 2
done
[ "${n:-0}" -ge 3 ] || { echo "prepare: only ${n:-0} live DataNodes" >&2; exit 1; }
$H dfs -mkdir -p /ec
$H ec -enablePolicy -policy XOR-2-1-1024k
$H ec -setPolicy -path /ec -policy XOR-2-1-1024k
head -c 4194304 /dev/urandom > /work/tmp/f4m
$H dfs -put /work/tmp/f4m /ec/f4m
$H dfs -ls /ec
for p in $(ps -eo pid,args | awk '/melt.node=dn[23]/ && !/awk/ {print $1}'); do kill -9 "$p"; done
sleep 2
echo "prepare done"
