#!/bin/bash
# 26_Hadoop_4 prepare (once after the health check, inside the container): wait for 3 live DataNodes, enable the erasure coding policy XOR-2-1-1024k on /ec, write a 6 MB file (one block
# group of 3 internal blocks, one per DataNode) and place it so that DataNode 1 (the leaking JVM) holds internal block 1. Writing is repeated until the NameNode's random placement gives
# that (about 3 tries). Then the DataNode that holds internal block 0 is killed and waited for until the NameNode has declared it dead: a checksum request skips the missing block 0 and
# DataNode 1, the first live location, recalculates it (the fault of the lead; the survey stopped the DataNode with data block index 0 the same way).
set -eu
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
export HADOOP_HOME=/work/hadoop-3.3.0 HADOOP_CONF_DIR=/work/run/conf_client HADOOP_LOG_DIR=/logs/hdfs/client HADOOP_ROOT_LOGGER=WARN,console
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
# fixed content (2026-12-31, docs/S29): the checksum the trigger prints is then the same in every boot and leg, so it can be compared. 6 MB as before, not compressible:
# sha256 of "26_Hadoop_4:<i>" for i = 0 .. 196607 (32 bytes each). Before it was /dev/urandom, a different file and checksum at every boot.
python3 -I -c 'import hashlib, sys; w = sys.stdout.buffer.write; [w(hashlib.sha256(b"26_Hadoop_4:%d" % i).digest()) for i in range(196608)]' > /work/tmp/f6m
[ "$(stat -c %s /work/tmp/f6m)" = 6291456 ] || { echo "prepare: /work/tmp/f6m has the wrong size" >&2; exit 1; }
holder() {   # <group id> <internal block index> -> DataNode number that stores blk_<group id + index>
  local id=$(( $1 + $2 )) d
  for d in 1 2 3; do
    [ -n "$(find /work/run/data/dn$d -name "blk_$id" 2>/dev/null | head -1)" ] && { echo $d; return; }
  done
  echo 0
}
placed=no
for attempt in $(seq 1 30); do
  $H dfs -rm -skipTrash /ec/f1 >/dev/null 2>&1 || true
  $H dfs -put /work/tmp/f6m /ec/f1
  gid=$($H fsck /ec/f1 -files -blocks 2>/dev/null | grep -o 'blk_-\?[0-9]*' | head -1 | sed 's/blk_//')
  [ -n "$gid" ] || { echo "prepare: no block group id in fsck" >&2; exit 1; }
  h0=$(holder "$gid" 0); h1=$(holder "$gid" 1); h2=$(holder "$gid" 2)
  echo "attempt $attempt group $gid: block0 on dn$h0, block1 on dn$h1, block2 on dn$h2"
  if [ "$h1" = 1 ] && [ "$h0" != 0 ] && [ "$h0" != 1 ]; then placed=yes; break; fi
done
[ "$placed" = yes ] || { echo "prepare: no placement with block 1 on dn1" >&2; exit 1; }
for p in $(ps -eo pid,args | awk -v n="melt.node=dn$h0" 'index($0, n) && !/awk/ {print $1}'); do kill -9 "$p"; done
for i in $(seq 1 60); do
  d=$($H dfsadmin -report 2>/dev/null | awk '/Dead datanodes/ {gsub(/[^0-9]/, "", $3); print $3}')
  [ "${d:-0}" -ge 1 ] && break
  sleep 2
done
[ "${d:-0}" -ge 1 ] || { echo "prepare: dn$h0 not declared dead" >&2; exit 1; }
echo "prepare done"
