#!/bin/bash
# 3_Drill boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Drill 1.16.0 drillbit (DRILL-7290): KafkaStoragePlugin.registerConsumer keeps every KafkaConsumer that JsonMessageReader.getConsumer creates (one per query of the Kafka storage
# plugin) in a Guava Closer until the plugin closes, so each query leaves a consumer (1 epoll, 2 pipes, 2 sockets) open.
# Second system (pristine tree base/kafka_2.12-2.3.1, never woven, in both containers): the ZooKeeper bundled in the Kafka distribution (Drill's default distributed mode needs one) and one
# Kafka broker on 127.0.0.1:9092. Both run with the same fd limit as the drillbit and do not write EMFILE notes (EMFILE_NOTE_FILE unset for them). State is wiped at every boot, so the
# topic, the messages and the Drill storage plugin are created again by prepare.sh. The drillbit keeps its launcher defaults (-Xms4G -Xmx4G -XX:MaxDirectMemorySize=8G): deviation from the
# "no -Xmx" rule, as in the survey.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-drill-1.16.0
KAFKA=/work/kafka_2.12-2.3.1
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# processes of an earlier boot may still run in this container: stop all three and wait until they are gone
# (SC: stopped by PID, not by pkill -f)
srv_pids() { ps -eo pid,args | awk '/java/ && (/exec\.server\.Drillbit/ || /kafka\.Kafka/ || /QuorumPeerMain/) && !/awk/ {print $1}'; }
for _p in $(srv_pids); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(srv_pids)" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run/zk /work/run/kafka /work/tmp "$LOG_DIR/kafka" "$LOG_DIR/drill"
cat > /work/run/zk.properties <<EOP
dataDir=/work/run/zk
clientPort=2181
maxClientCnxns=0
EOP
cat > /work/run/kafka.properties <<EOP
broker.id=0
listeners=PLAINTEXT://127.0.0.1:9092
advertised.listeners=PLAINTEXT://127.0.0.1:9092
log.dirs=/work/run/kafka
num.partitions=1
offsets.topic.replication.factor=1
transaction.state.log.replication.factor=1
transaction.state.log.min.isr=1
zookeeper.connect=localhost:2181/kafka
EOP
export JAVA_TOOL_OPTIONS=""
TS="$(date +%s)"
( cd /work/run; unset EMFILE_NOTE_FILE; ulimit -n "$FD_LIMIT"; export KAFKA_HEAP_OPTS=" " LOG_DIR="$LOG_DIR/kafka"; exec setsid "$KAFKA/bin/zookeeper-server-start.sh" /work/run/zk.properties ) < /dev/null > "$LOG_DIR/zk_${MODE}_${TS}.out" 2>&1 &
for i in $(seq 1 30); do (exec 3<>/dev/tcp/127.0.0.1/2181) 2>/dev/null && break; sleep 1; done
( cd /work/run; unset EMFILE_NOTE_FILE; ulimit -n "$FD_LIMIT"; export KAFKA_HEAP_OPTS=" " LOG_DIR="$LOG_DIR/kafka"; exec setsid "$KAFKA/bin/kafka-server-start.sh" /work/run/kafka.properties ) < /dev/null > "$LOG_DIR/kafka_${MODE}_${TS}.out" 2>&1 &
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/9092) 2>/dev/null && break; sleep 1; done

H="/work/$DIST"
BOOT_LOG="$LOG_DIR/drill_${MODE}_${TS}.out"
( cd "$H"; ulimit -n "$FD_LIMIT"; export DRILL_LOG_DIR="$LOG_DIR/drill" DRILL_PID_DIR=/work/run DRILL_TMP_DIR=/work/tmp DRILL_JAVA_OPTS="${OPTS[*]}"; exec setsid bin/drillbit.sh run ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  (exec 3<>/dev/tcp/127.0.0.1/8047) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(pgrep -f 'exec.server.Drillbit' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
