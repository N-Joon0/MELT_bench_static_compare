#!/bin/bash
# 83_HBase_7 prepare (inside the container, after the health check, before any trigger): create table t1 (family f), load three batches with a flush each (three store files), let Trig94 pick the victim
# store file and save a good copy, then wait until the JVM start-up is over (young GC count stable for 15 s: the Cleaner closes leaked fds at every collection).
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin
CP="/work/conf:/work/hbase-0.94.3/hbase-0.94.3.jar:/work/hbase-0.94.3/lib/*"
export JAVA_TOOL_OPTIONS="-XX:+IgnoreUnrecognizedVMOptions"
run() { $J/java -cp "$CP" /scenario/driver/"$@" 2>&1 | grep -v 'INFO\|WARN\|DEBUG\|Picked up\|SLF4J'; }
# the master port opens before the master has finished initialising: retry create until the table exists
for i in $(seq 1 60); do
  o=$(run Cli94.java create)
  if ! echo "$o" | grep -q "Exception" || echo "$o" | grep -q "TableExistsException"; then break; fi
  sleep 2
done
for b in a b c; do run Cli94.java load 200 $b; done
run Trig94.java prep || exit 1
[ -s /work/victim.path ] || { echo "prepare: no victim file" >&2; exit 1; }
ls /work/hbase-data/t1/*/f | head
P=$(ps -eo pid,args | awk '/org.apache.hadoop.hbase.master.HMaster/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J/jstat -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
