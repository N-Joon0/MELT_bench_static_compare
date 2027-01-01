#!/bin/bash
# 78_HBase_5 prepare (inside the container, after the health check, before any trigger), as the survey's setup_repl.sh: create table t1 (family cf, REPLICATION_SCOPE 1) on the peer
# cluster B and on cluster A, add peer 1 on A (CLUSTER_KEY localhost:2182:/hbase), put one row into t1 on A. Then wait until both RegionServers of A run a replication source for
# peer 1 (the queue of rs1 that rs2 claims at every trigger).
set -u
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
HB=/work/hbase-2.6.0-hadoop3
unset EMFILE_NOTE_FILE
export JAVA_TOOL_OPTIONS="-Djava.io.tmpdir=/work/tmp" HBASE_LOG_DIR=/work/tmp/shell_logs
mkdir -p /work/tmp/shell_logs
shellrun() { # conf-dir script-text
  local O=/work/tmp/prep_shell_$(basename "$1").out
  printf "%s\nexit\n" "$2" | HBASE_CONF_DIR=$1 "$HB/bin/hbase" shell -n > "$O" 2>&1
  grep -q "ERROR" "$O" && { echo "prepare: hbase shell ($1) reported an error: $(grep ERROR "$O" | head -2)" >&2; return 1; }
  return 0
}
shellrun /work/confB "create 't1', {NAME => 'cf', REPLICATION_SCOPE => 1}" || exit 1
shellrun /work/confA "create 't1', {NAME => 'cf', REPLICATION_SCOPE => 1}
add_peer '1', CLUSTER_KEY => 'localhost:2182:/hbase'
list_peers
put 't1', 'r0', 'cf:q', 'v0'" || exit 1
for i in $(seq 1 120); do
  n1=$(grep -c "peerId=1, queueId=1 (queues=1) is replicating from cluster" /logs/hbase-meltrs1-regionserver-*.log 2>/dev/null | tail -1)
  n2=$(grep -c "peerId=1, queueId=1 (queues=1) is replicating from cluster" /logs/hbase-meltrs2-regionserver-*.log 2>/dev/null | tail -1)
  [ "${n1:-0}" -ge 1 ] && [ "${n2:-0}" -ge 1 ] && { echo "prepare done: t1 and peer 1 created, replication sources of peer 1 on rs1 and rs2 up after $i s"; exit 0; }
  sleep 1
done
echo "prepare: replication sources of peer 1 not seen on both RegionServers after 120 s (rs1 ${n1:-0}, rs2 ${n2:-0})" >&2
exit 1
