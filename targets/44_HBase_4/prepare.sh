#!/bin/bash
# 44_HBase_4 prepare (inside the container, after the health check, before any trigger): create table t1 (family f) with one row and flush it, so that the only region has a store file; cache the
# HBase client class path in /work/run/cp.txt (the trigger needs it); then wait until the JVM start-up of both RegionServers is over (young GC counts stable for 15 s): the Cleaner closes the
# leaked fds at every collection, so triggers sent in the start-up GC phase leave no growth.
set -u
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64
export HBASE_CONF_DIR=/work/run/conf1
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=2"
HB=/work/hbase-2.5.2-hadoop3
# sessions-1 trigger (2026-12-23): C families x F flushes = C*F store files in the only region, compaction off for t1 (table attribute), so one move makes warmupHRegion open
# (and leak, HBASE-27547) C*F store-file readers on the destination RegionServer instead of 1.
C=${HB44_C:-8}; F=${HB44_F:-12}
{
  printf "create 't1'"; for c in $(seq 0 $((C-1))); do printf ", 'f$c'"; done; printf "\n"
  printf "alter 't1', {COMPACTION_ENABLED => false}\n"
  for r in $(seq 1 $F); do
    for c in $(seq 0 $((C-1))); do printf "put 't1', 'r$r', 'f$c:c', 'v'\n"; done
    printf "flush 't1'\n"
  done
  printf "exit\n"
} > /work/tmp/prep_shell.in
"$HB/bin/hbase" shell -n < /work/tmp/prep_shell.in > /work/tmp/prep_shell.out 2>&1
grep -q "ERROR" /work/tmp/prep_shell.out && { echo "prepare: hbase shell reported an error: $(grep ERROR /work/tmp/prep_shell.out | head -2)" >&2; exit 1; }
"$HB/bin/hbase" classpath > /work/run/cp.txt 2>/dev/null
[ -s /work/run/cp.txt ] || { echo "prepare: hbase classpath empty" >&2; exit 1; }
J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
PS=$(ps -eo pid,args | awk '/regionserver.HRegionServer/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}')
[ -n "$PS" ] || { echo "prepare: no region server process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=""
  for P in $PS; do c="$c $($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')"; done
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: table t1 created, gc counts stable at$c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
