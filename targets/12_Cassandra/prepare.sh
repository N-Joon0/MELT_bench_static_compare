#!/bin/bash
# 12_Cassandra prepare (inside the container, after the health check, before any trigger): keyspace K, column family t (compaction off), four sstables with data (flush after each write), then a
# row tombstone flushed into a fifth (newest) sstable; every later read of t['k'] passes CollationController.collectAllData with a tombstone in the newest sstable. Then wait until the JVM
# start-up is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at every collection, so triggers sent during the start-up GC phase leave no growth.
set -u
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64
D=/work/apache-cassandra-1.1.4
cli() { "$D/bin/cassandra-cli" -h 127.0.0.1 -p 9160 "$@"; }
printf "create keyspace K with placement_strategy='org.apache.cassandra.locator.SimpleStrategy' and strategy_options={replication_factor:1};\nuse K;\ncreate column family t with comparator=UTF8Type and default_validation_class=UTF8Type and key_validation_class=UTF8Type and min_compaction_threshold=0 and max_compaction_threshold=0;\n" | cli > /work/tmp/prep1.out 2>&1
grep -q "Connected" /work/tmp/prep1.out || { echo "prepare: schema failed: $(tail -5 /work/tmp/prep1.out)" >&2; exit 1; }
for c in a b c d; do
  printf "use K;\nset t['k']['$c']='1';\n" | cli > /work/tmp/prep_$c.out 2>&1
  "$D/bin/nodetool" -h 127.0.0.1 flush K t || { echo "prepare: flush $c failed" >&2; exit 1; }
done
printf "use K;\ndel t['k'];\n" | cli > /work/tmp/prep_del.out 2>&1
"$D/bin/nodetool" -h 127.0.0.1 flush K t || { echo "prepare: flush of the tombstone failed" >&2; exit 1; }
ls /work/data/data/K/t/ | grep -c Data.db > /work/tmp/sstables.count
J=$JAVA_HOME/bin/jstat
P=$(ps -eo pid,args | awk '/CassandraDaemon/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no cassandra process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: $(cat /work/tmp/sstables.count) sstables, gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
