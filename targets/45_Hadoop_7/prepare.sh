#!/bin/bash
# 45_Hadoop_7 prepare (inside the container, after the health check, before any trigger): wait until the DataNode has registered at the NameNode, write the 20 1 KB files /f1../f20 (one block each), then
# delete the .meta files of their blocks in the DataNode storage; every later short-circuit read of one of them makes DataNode.requestShortCircuitFdsForRead open the block file and then fail on the missing meta
# file (the block fd stays open). Then wait until the JVM start-up is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at every collection.
set -u
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export HADOOP_CONF_DIR=/work/run/conf
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=2"
H=/work/hadoop-3.5.0/bin/hdfs
live=no
for i in $(seq 1 60); do
  $H dfsadmin -report 2>/dev/null | grep -q "Live datanodes (1)" && { live=yes; break; }
  sleep 2
done
[ "$live" = yes ] || { echo "prepare: datanode did not register" >&2; exit 1; }
head -c 1024 /dev/zero | tr '\0' 'a' > /work/tmp/f1.dat
# 20 one-block files (multi-fd trigger, 2026-12-22): /f1../f20, all block meta files deleted (the trigger reads all 20 in one client)
for k in $(seq 1 20); do cp /work/tmp/f1.dat /work/tmp/f$k.dat; done
$H dfs -put -f $(for k in $(seq 1 20); do echo /work/tmp/f$k.dat; done) / || { echo "prepare: put failed" >&2; exit 1; }
for k in $(seq 1 20); do $H dfs -mv /f$k.dat /f$k || { echo "prepare: mv failed" >&2; exit 1; }; done
M=$(find /work/run/data/dn -name 'blk_*.meta')
[ "$(echo "$M" | grep -c meta)" -ge 20 ] || { echo "prepare: expected 20 block meta files, found $(echo "$M" | grep -c meta)" >&2; exit 1; }
rm -f $M
J=/usr/lib/jvm/java-17-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/org.apache.hadoop.hdfs.server.datanode.DataNode/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no datanode process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: meta file deleted ($M), gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
