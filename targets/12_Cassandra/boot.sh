#!/bin/bash
# 12_Cassandra boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Cassandra 1.1.4 on JDK 11, one node (CASSANDRA-4571): CollationController.collectAllData drops the older sstable iterators without closing them when a row tombstone sits in the newest
# sstable, so every read of such a row leaves one fd per older sstable (4 in the survey) open.
# BASELINE ONLY for now: aj / rm legs are added when the MELT side is built. conf edits of the survey, applied to the tree idempotently at every boot: cassandra-env.sh without
# -XX:ThreadPriorityPolicy=42 and -XX:+UseParNewGC (JDK 11 rejects them) and -Xss256k; cassandra.yaml (rpc_address 0.0.0.0 so that the generator container reaches thrift) and log4j-server.properties paths moved from /var/... to /work and /logs. Heap as computed by the
# shipped script. State (/work/data) is wiped at every boot; prepare.sh creates the schema and the sstables.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=9160
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=apache-cassandra-1.1.4
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/CassandraDaemon/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/CassandraDaemon/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

cd "/work/$DIST" || exit 1
E=conf/cassandra-env.sh
[ -f $E.orig ] || cp $E $E.orig
sed -e '/ThreadPriorityPolicy=42/d' -e '/UseParNewGC/d' -e 's/-Xss128k/-Xss256k/; s/-Xss160k/-Xss256k/' $E.orig > $E
Y=conf/cassandra.yaml
[ -f $Y.orig ] || cp $Y $Y.orig
sed -e 's#/var/lib/cassandra/#/work/data/#g' -e 's/^rpc_address:.*/rpc_address: 0.0.0.0/' $Y.orig > $Y
L=conf/log4j-server.properties
[ -f $L.orig ] || cp $L $L.orig
sed -e 's#/var/log/cassandra/#/logs/#g' $L.orig > $L
rm -rf /work/data /work/tmp
mkdir -p /work/data /work/tmp "$LOG_DIR"
export JVM_EXTRA_OPTS=" -Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT" && exec setsid bin/cassandra -f ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 200); do
  if (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/CassandraDaemon/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -12 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
