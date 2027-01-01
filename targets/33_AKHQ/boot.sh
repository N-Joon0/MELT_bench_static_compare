#!/bin/bash
# 33_AKHQ boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# AKHQ (KafkaHQ) 0.5.1 (tchiotludo/akhq#43): RecordRepository.consumeOldest creates a KafkaConsumer for every view of a topic's data page and never closes it (about 10 fds per view: socket(s),
# epoll, 2 pipes per Kafka selector).
# Second system (pristine tree base/kafka_2.12-2.2.0, never woven, in both containers): one Kafka broker on localhost:9092 and the ZooKeeper bundled in its distribution, both with the same fd
# limit as AKHQ and without EMFILE notes (EMFILE_NOTE_FILE unset for them). State is wiped at every boot; topic t1 (3 partitions, 200 messages) is created by prepare.sh.
# AKHQ runs as `java -jar kafkahq.jar` with the survey's config akhq.yml and the JVM's default heap (no flag of ours).
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=akhq
KAFKA=/work/kafka_2.12-2.2.0
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# processes of an earlier boot may still run in this container: stop all three and wait until they are gone
# (SC: stopped by PID, not by pkill -f)
srv_pids() { ps -eo pid,args | awk '/java/ && (/kafkahq\.jar/ || /kafka\.Kafka/ || /QuorumPeerMain/) && !/awk/ {print $1}'; }
for _p in $(srv_pids); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(srv_pids)" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run/zk /work/run/kafka /work/tmp "$LOG_DIR/kafka"
cat > /work/run/zk.properties <<EOP
dataDir=/work/run/zk
clientPort=2181
maxClientCnxns=0
EOP
cp "$KAFKA/config/server.properties" /work/run/server.properties
sed -i -e 's#^log.dirs=.*#log.dirs=/work/run/kafka#' -e 's#^offsets.topic.replication.factor=.*#offsets.topic.replication.factor=1#' /work/run/server.properties
printf '\nlisteners=PLAINTEXT://localhost:9092\nadvertised.listeners=PLAINTEXT://localhost:9092\n' >> /work/run/server.properties
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (Micronaut: failed to create a child event loop, Too many open files); results/boot_noapc_2026-12-08/33_AKHQ_base.json.
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4"
TS="$(date +%s)"
( cd /work/run; unset EMFILE_NOTE_FILE; ulimit -n "$FD_LIMIT"; export KAFKA_HEAP_OPTS=" " LOG_DIR="$LOG_DIR/kafka"; exec setsid "$KAFKA/bin/zookeeper-server-start.sh" /work/run/zk.properties ) < /dev/null > "$LOG_DIR/zk_${MODE}_${TS}.out" 2>&1 &
for i in $(seq 1 30); do (exec 3<>/dev/tcp/127.0.0.1/2181) 2>/dev/null && break; sleep 1; done
( cd /work/run; unset EMFILE_NOTE_FILE; ulimit -n "$FD_LIMIT"; export KAFKA_HEAP_OPTS=" " LOG_DIR="$LOG_DIR/kafka"; exec setsid "$KAFKA/bin/kafka-server-start.sh" /work/run/server.properties ) < /dev/null > "$LOG_DIR/kafka_${MODE}_${TS}.out" 2>&1 &
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/9092) 2>/dev/null && break; sleep 1; done

BOOT_LOG="$LOG_DIR/akhq_${MODE}_${TS}.out"
JAR=/work/kafkahq.jar     # SC: the jar of the distribution itself, the one sc_build.py swaps into (MELT_bench runs a copy in akhq/)
( cd /work/run; ulimit -n "$FD_LIMIT"; exec setsid "$JAVA_HOME/bin/java" "${OPTS[@]}" -Djava.io.tmpdir=/work/tmp -Dmicronaut.config.files=/work/akhq.yml -jar "$JAR" ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 90); do
  (exec 3<>/dev/tcp/127.0.0.1/8080) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/java/ && /kafkahq\.jar/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
