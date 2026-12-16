#!/bin/bash
# normal-trigger helper of 12_Cassandra (S8 search 2026-12-15): creates, on first use and under a lock, column family K.u with the rows r1 and r2 flushed into one sstable.
# The normal triggers read or maintain K.u only; the leak column family K.t of prepare.sh is never touched. Boot wipes /work/tmp, so the flag is per boot.
set -u
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64
D=/work/apache-cassandra-1.1.4
FLAG=/work/tmp/normal_setup.done
[ -f "$FLAG" ] && exit 0
exec 9>/work/tmp/normal_setup.lock
flock 9
[ -f "$FLAG" ] && exit 0
printf "use K;\ncreate column family u with comparator=UTF8Type and default_validation_class=UTF8Type and key_validation_class=UTF8Type;\nset u['r1']['c']='v1';\nset u['r2']['c']='v2';\nget u['r1'];\n" \
  | "$D/bin/cassandra-cli" -h 127.0.0.1 -p 9160 > /work/tmp/normal_setup.out 2>&1
grep -q "Returned 1 results" /work/tmp/normal_setup.out || { echo "normal_setup: cli failed: $(tail -3 /work/tmp/normal_setup.out)" >&2; exit 1; }
"$D/bin/nodetool" -h 127.0.0.1 flush K u || { echo "normal_setup: flush failed" >&2; exit 1; }
touch "$FLAG"
