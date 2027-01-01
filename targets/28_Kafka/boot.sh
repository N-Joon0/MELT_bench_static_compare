#!/bin/bash
# 28_Kafka boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Kafka 1.0.0 (KAFKA-6529): the broker's network Selector keeps a channel with staged receives in closingChannels after a failed write; its socket fd leaks.
# ZooKeeper of the distribution runs next to the broker (second process).
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; MELT_FLAGS stays empty).
# The fd limit applies to both JVMs. No ActiveProcessorCount flag: boot test 2026-12-08 starts at nofile 1024 on the 512-CPU host without it.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=9092
STATE_DIR=/work/run
LOG_DIR=/logs
JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=kafka_2.11-1.0.0
MELT_FLAGS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# a server of an earlier boot may still run in this container: stop both JVMs and wait until they are gone
# (SC: stopped by PID, not by pkill -f)
srv_pids() { ps -eo pid,args | awk '/java/ && (/kafka\.Kafka/ || /QuorumPeerMain/) && !/awk/ {print $1}'; }
for _p in $(srv_pids); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(srv_pids)" ] && break; sleep 1; done
sleep 1

# clean state of earlier boots; the pristine tree stays in /work, each boot runs a fresh copy
rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR" "$LOG_DIR"
cp -r "/work/$DIST" "$STATE_DIR/kafka"
K="$STATE_DIR/kafka"
sed -i "s#^dataDir=.*#dataDir=$STATE_DIR/zk#" "$K/config/zookeeper.properties"
sed -i "s#^log.dirs=.*#log.dirs=$STATE_DIR/kafka-logs#" "$K/config/server.properties"

export JAVA_HOME
export JAVA_TOOL_OPTIONS=""
export LOG_DIR="$LOG_DIR/kafka"
mkdir -p "$LOG_DIR"
TS="$(date +%s)"
# EXTRA_ARGS: kafka-run-class.sh of 1.0.0 would pass -loggc, which JDK 11 rejects ("Unrecognized VM option PrintGCDateStamps")
( cd "$K"; ulimit -n "$FD_LIMIT"; EXTRA_ARGS='-name zookeeper' exec setsid bin/zookeeper-server-start.sh config/zookeeper.properties ) < /dev/null > "$LOG_DIR/zk_${MODE}_${TS}.out" 2>&1 &
for i in $(seq 1 30); do (exec 3<>/dev/tcp/127.0.0.1/2181) 2>/dev/null && break; sleep 1; done
( cd "$K"; ulimit -n "$FD_LIMIT"; export KAFKA_OPTS="${MELT_FLAGS[*]}"; EXTRA_ARGS='-name kafkaServer' exec setsid bin/kafka-server-start.sh config/server.properties ) < /dev/null > "$LOG_DIR/kafka_${MODE}_${TS}.out" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 90); do
  (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(pgrep -o -f 'kafka\.Kafka')"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -5 "$LOG_DIR/kafka_${MODE}_${TS}.out" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/kafka_${MODE}_${TS}.out"
