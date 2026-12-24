#!/bin/bash
# 59_Cassandra_4 prepare (inside the container, after the health check, before any trigger): keyspace ks with the default column family cf (no compression), then wait until the JVM start-up is
# over (young GC count stable for 15 s): the Cleaner closes the leaked fds at every collection, so triggers sent during the start-up GC phase leave no growth.
set -u
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64
D=/work/apache-cassandra-1.0.6
printf "create keyspace ks with placement_strategy='org.apache.cassandra.locator.SimpleStrategy' and strategy_options={replication_factor:1};\nuse ks;\ncreate column family cf with comparator=UTF8Type and default_validation_class=UTF8Type and key_validation_class=UTF8Type;\n" | "$D/bin/cassandra-cli" -h 127.0.0.1 -p 9160 > /work/tmp/prep1.out 2>&1
# sessions-1 trigger (2026-12-23): NCF column families cf0..cf{NCF-1}, each seeded with one row and flushed (one sstable each); one trigger adds one sstable per family and
# runs one keyspace-wide flush and compact, so CompactionTask.execute (CASSANDRA-3616) leaks its extra writer once per family (2 fds each) per trigger.
NCF=40
{ echo "use ks;"; for c in $(seq 0 $((NCF-1))); do echo "create column family cf$c with comparator=UTF8Type and default_validation_class=UTF8Type and key_validation_class=UTF8Type;"; done
  for c in $(seq 0 $((NCF-1))); do echo "set cf$c['r']['c']='seed';"; done; } | "$D/bin/cassandra-cli" -h 127.0.0.1 -p 9160 > /work/tmp/prep2.out 2>&1
"$D/bin/nodetool" -h 127.0.0.1 flush ks || { echo "prepare: seed flush failed" >&2; exit 1; }
echo "prepare: $NCF column families seeded"
grep -q "Connected" /work/tmp/prep1.out || { echo "prepare: schema failed: $(tail -5 /work/tmp/prep1.out)" >&2; exit 1; }
J=$JAVA_HOME/bin/jstat
P=$(ps -eo pid,args | awk '/CassandraDaemon/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no cassandra process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
