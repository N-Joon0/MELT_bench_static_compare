#!/bin/bash
# 5_Hadoop_2 prepare (once after the health check, inside the container). boot.sh wrote NGROUPS erasure-coded files (XOR-2-1-1024k, one block group each) while only
# DataNodes 1-3 were alive, so every group has internal blocks on DataNodes 1, 2 and 3 and DataNode 4 (the leaking JVM) holds none. The fault is set ONCE:
#  1. every block DATA file of DataNode 2 is replaced by an empty directory of the same name (the .meta file stays). DataNode 2 keeps the replica in its volume map and
#     the NameNode keeps it as a live source, but every read of it fails in BlockSender (FileNotFoundException "(Is a directory)" when the data file is opened) and
#     DataNode 2 answers OP_READ_BLOCK with status ERROR. Deleting the files (the survey's fault) is one-shot instead: a missing file makes DataNode 2 invalidate the
#     replica and tell the NameNode at the first failed read ("BlockId ... is not valid", FsDatasetImpl.validateBlockFile -> BlockSender -> notifyNamenodeDeletedBlock),
#     after which the group is lost and never reconstructed again. VolumeScanner ignores FileNotFoundException, so it does not report the replicas as bad.
#  2. DataNode 1 is killed and waited for until the NameNode declares it dead (about 14 s with the heartbeat settings of boot.sh).
# Then the NameNode schedules reconstruction of every group (one internal block lost on DataNode 1) to the only possible target, DataNode 4 (DataNodes 2 and 3 already
# hold a block of the group), at about 2 tasks per second (2 EC commands per heartbeat, dfs.namenode.replication.max-streams 2). Each task opens readers to DataNode 3
# (ok) and DataNode 2 (ERROR): StripedBlockReader.createBlockReader leaks the connected peer of the failed read (HDFS-13039), the task fails ("Can't find minimum
# sources"), the NameNode re-schedules the group after the shipped pending timeout (300 s). prepare ends when the first leak line is in DataNode 4's log.
set -eu
unset EMFILE_NOTE_FILE
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}" JAVA_TOOL_OPTIONS="-Djava.io.tmpdir=/work/tmp"
export HADOOP_HOME=/work/hadoop-3.0.0 HADOOP_CONF_DIR=/work/run/conf_client HADOOP_LOG_DIR=/logs/hdfs/client HADOOP_ROOT_LOGGER=WARN,console
H=$HADOOP_HOME/bin/hdfs
for i in $(seq 1 60); do
  n=$($H dfsadmin -report 2>/dev/null | awk '/Live datanodes/ {gsub(/[^0-9]/, "", $3); print $3}')
  [ "${n:-0}" -ge 4 ] && break
  sleep 2
done
[ "${n:-0}" -ge 4 ] || { echo "prepare: only ${n:-0} live DataNodes" >&2; exit 1; }
d4=$(find /work/run/data/dn4 -name 'blk_*' 2>/dev/null | wc -l)
[ "$d4" -eq 0 ] || { echo "prepare: DataNode 4 holds $d4 block files (placement broken)" >&2; exit 1; }
# DataNode 2's DirectoryScanner (shipped interval 6 h, first run at a random offset after its start) would find the data files missing and drop the faulted
# replicas, which ends the leak. Its start time is in the log: print it (a run that reaches EMFILE takes minutes, so a scan inside the run is unlikely).
echo "prepare: $(grep -h -m1 'Periodic Directory Tree Verification scan starting at' /logs/hdfs/dn2.out | sed 's/.*scan starting at/DataNode 2 first DirectoryScanner run at/') (now $(date '+%m/%d/%y %H:%M'))"
nf=0
for f in $(find /work/run/data/dn2 -type f -name 'blk_*' ! -name '*.meta'); do rm -f "$f"; mkdir "$f"; nf=$((nf + 1)); done
echo "prepare: $nf data files of DataNode 2 replaced by directories"
[ "$nf" -ge 1 ] || { echo "prepare: no block files on DataNode 2" >&2; exit 1; }
for p in $(ps -eo pid,args | awk '/melt.node=dn1 / && !/awk/ {print $1}'); do kill -9 "$p"; done
for i in $(seq 1 60); do
  d=$($H dfsadmin -report 2>/dev/null | awk '/Dead datanodes/ {gsub(/[^0-9]/, "", $3); print $3}')
  [ "${d:-0}" -ge 1 ] && break
  sleep 2
done
[ "${d:-0}" -ge 1 ] || { echo "prepare: dn1 not declared dead" >&2; exit 1; }
for i in $(seq 1 120); do
  grep -q 'Exception while creating remote block reader' /logs/dn4.log && { echo "prepare done (first leak line after $i s)"; exit 0; }
  sleep 1
done
echo "prepare: no reconstruction read failure in /logs/dn4.log within 120 s" >&2
exit 1
