#!/bin/bash
# 59_Cassandra_4 trigger (inside the target container): one row into each of the NCF=40 column families cf0..cf39 (one cassandra-cli session), nodetool flush ks (one new sstable
# per family), then nodetool compact ks (one major compaction per family). CompactionTask.execute (CASSANDRA-3616) leaves the writer it creates after the last row open:
# cfN-tmp-*-Data.db and -Index.db stay open (2 fds per compaction, 80 per trigger). $1 = unique, used in the values. Before 2026-12-23: 100 rows twice into cf, compact ks cf (2 fds per trigger).
set -u
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64
D=/work/apache-cassandra-1.0.6
U="${1:-0}"
# since 2026-12-23: one row into each of the cf0..cf{NCF-1} families (one cli session), one keyspace-wide flush (one new sstable per family) and one keyspace-wide
# major compaction (getValidColumnFamilies: every family of ks), so one trigger runs NCF compactions and leaks 2 fds per family.
NCF=40
{ echo "use ks;"; for c in $(seq 0 $((NCF-1))); do echo "set cf$c['r']['c']='v${U}';"; done; } | "$D/bin/cassandra-cli" -h 127.0.0.1 -p 9160 > /dev/null 2>&1 || exit 1
"$D/bin/nodetool" -h 127.0.0.1 flush ks || exit 2
"$D/bin/nodetool" -h 127.0.0.1 compact ks || exit 3
