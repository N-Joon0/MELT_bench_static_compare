#!/bin/bash
# 35_Hadoop_5 prepare (once after the health check, inside the container): wait for the DataNode and the NodeManager, run the example job `pi 2 10` (its containers write their logs, which the NodeManager
# aggregates into one IFile in HDFS), wait for the aggregated file, and write the JHS path of the container log page of the job's second container into /work/run/log_path (the trigger views it).
set -eu
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
VER=3.2.4
export HADOOP_HOME=/work/hadoop-$VER HADOOP_CONF_DIR=/work/run/conf HADOOP_LOG_DIR=/logs/hdfs/client
H=$HADOOP_HOME/bin/hdfs
Y=$HADOOP_HOME/bin/yarn
export HADOOP_ROOT_LOGGER=WARN,console
for i in $(seq 1 60); do
  n=$($H dfsadmin -report 2>/dev/null | awk '/Live datanodes/ {gsub(/[^0-9]/, "", $3); print $3}')
  [ "${n:-0}" -ge 1 ] && break
  sleep 2
done
[ "${n:-0}" -ge 1 ] || { echo "prepare: no live DataNode" >&2; exit 1; }
for i in $(seq 1 60); do
  $Y node -list 2>/dev/null | grep -q RUNNING && break
  sleep 2
done
$Y node -list 2>/dev/null | grep -q RUNNING || { echo "prepare: no running NodeManager" >&2; exit 1; }
$H dfs -mkdir -p /user/root
HADOOP_ROOT_LOGGER=INFO,console $Y jar $HADOOP_HOME/share/hadoop/mapreduce/hadoop-mapreduce-examples-$VER.jar pi 2 10 > /work/tmp/pi.out 2>&1 || { tail -20 /work/tmp/pi.out >&2; echo "prepare: pi job failed" >&2; exit 1; }
app=$(grep -o 'application_[0-9]*_[0-9]*' /work/tmp/pi.out | head -1)
[ -n "$app" ] || { echo "prepare: no application id in the pi output" >&2; exit 1; }
ts=$(echo "$app" | cut -d_ -f2); num=$(echo "$app" | cut -d_ -f3)
found=no
for i in $(seq 1 90); do
  if $H dfs -ls -R /tmp/logs-ifile 2>/dev/null | grep "$app" | grep -q '45454' ; then found=yes; break; fi
  sleep 2
done
[ "$found" = yes ] || { $H dfs -ls -R /tmp/logs-ifile >&2 || true; echo "prepare: no aggregated log of $app" >&2; exit 1; }
sleep 3
$H dfs -ls -R /tmp/logs-ifile | grep "$app"
nm=$($H dfs -ls -R /tmp/logs-ifile | grep "$app" | grep -o '[^/ ]*_45454' | head -1 | sed 's/_\([0-9]*\)$/:\1/')   # node id of the aggregated file name, e.g. localhost:45454
cid="container_${ts}_${num}_01_000002"
echo "/jobhistory/logs/$nm/$cid/$cid/root" > /work/run/log_path
echo "prepare done: $(cat /work/run/log_path)"
