#!/bin/bash
# 38_HBase_2 prepare (inside the container, after the health check, before any trigger): create table t1 (family cf, REPLICATION_SCOPE 1) on cluster A and on cluster B, add peer 1 on A
# (CLUSTER_KEY localhost:2182:/hbase), cache the HBase client class path in /work/run/cp.txt; then wait until the JVM start-up of both clusters is over (young GC counts stable for 15 s): the
# Cleaner closes the leaked WAL reader fds at every collection.
set -u
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
HB=/work/hbase-2.6.0-hadoop3
shellrun() { # conf-dir script-text
  printf "%s\nexit\n" "$2" | HBASE_CONF_DIR=$1 "$HB/bin/hbase" shell -n > /work/tmp/prep_shell_$(basename $1).out 2>&1
  grep -q "ERROR" /work/tmp/prep_shell_$(basename $1).out && { echo "prepare: hbase shell ($1) reported an error: $(grep ERROR /work/tmp/prep_shell_$(basename $1).out | head -2)" >&2; return 1; }
  return 0
}
shellrun /work/confB "create 't1', {NAME => 'cf', REPLICATION_SCOPE => 1}" || exit 1
shellrun /work/confA "create 't1', {NAME => 'cf', REPLICATION_SCOPE => 1}
add_peer '1', CLUSTER_KEY => 'localhost:2182:/hbase'" || exit 1
HBASE_CONF_DIR=/work/confA "$HB/bin/hbase" classpath > /work/run/cp.txt 2>/dev/null
[ -s /work/run/cp.txt ] || { echo "prepare: hbase classpath empty" >&2; exit 1; }
J="$JAVA_HOME/bin/jstat"
[ -x "$J" ] || J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
PS=$(ps -eo pid,args | awk '/org.apache.hadoop.hbase.master.HMaster/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}')
[ -n "$PS" ] || { echo "prepare: no hbase process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=""
  for P in $PS; do c="$c $($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')"; done
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: t1 and peer created, gc counts stable at$c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
