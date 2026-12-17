#!/bin/bash
# 20_Flume_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Flume 0.9.1 (Cloudera 0.9.1+29): two processes, the master (bin/flume master_nowatch, embedded ZooKeeper) and the node (bin/flume node_nowatch -n agent1, the target; its status HTTP port 35862 is
# the health port). The node gets its configuration (tail source of /work/tail/t.log, null sink) pushed by the flume shell in prepare.sh. Shipped defaults (no heap flags, shipped hadoop core jar).
# State is wiped at every boot. BASELINE ONLY for now: aj / rm legs are added when the MELT side is built.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=35862
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=flume-0.9.1+29
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/com.cloudera.flume/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/com.cloudera.flume/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/out /work/tail /work/tmp
mkdir -p /work/run /work/out /work/tail /work/tmp "$LOG_DIR"
echo "initial line" > /work/tail/t.log
export FLUME_LOG_DIR="$LOG_DIR" FLUME_PID_DIR=/work/run FLUME_HOME="/work/$DIST"
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
cd "/work/$DIST" || exit 1
( ulimit -n "$FD_LIMIT" && exec setsid bin/flume master_nowatch ) < /dev/null > "$LOG_DIR/master.out" 2>&1 &
sleep 8
( ulimit -n "$FD_LIMIT" && exec setsid bin/flume node_nowatch -n agent1 ) < /dev/null > "$LOG_DIR/node.out" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/com.cloudera.flume.agent.FlumeNode/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$LOG_DIR/node.out" >&2; tail -5 "$LOG_DIR/master.out" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/node.out"
