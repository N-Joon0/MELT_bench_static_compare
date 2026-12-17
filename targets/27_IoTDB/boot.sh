#!/bin/bash
# 27_IoTDB boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache IoTDB 1.0.0, three ConfigNode JVMs (cn1..cn3, ports 22277/22287/22297 internal, +1 consensus; shared lib/ of the distribution) forming one Ratis ConfigNode group; no DataNode.
# IOTDB-5118: ProcedureInfo.load and ProcedureStore.load call Files.list(procedureWalDir) and never close the stream; they run in ProcedureExecutor.init every time a ConfigNode becomes leader.
# Trigger (driver/elect.sh) = freeze the current leader JVM (SIGSTOP) until another ConfigNode is leader (+2 directory fds in its JVM), then SIGCONT.
# ActiveProcessorCount=4 is NEEDED here: boot test 2026-12-09 without it fails at nofile 1024 on the 512-CPU host (Ratis netty "failed to create a child event loop", epoll_create1() failed: Too many open files, ConfigNode exits in ConsensusManager init); evidence base/cn1/logs/log_confignode_all.log of that run (results/check_leak_27_IoTDB_2026-12-09 boot FAIL).
# BASELINE ONLY for now. Shipped confignode-env.sh heap policy (computed from the host memory). Its `ulimit -n 65535` cannot raise the limit (hard limit = fd_limit). State is wiped at every boot.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=/work/apache-iotdb-1.0.0-all-bin
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4"
PAT='org.apache.iotdb.confignode.service.ConfigNode'
for _p in $(ps -eo pid,args | awk -v p="$PAT" 'index($0,p) && !/awk/ {print $1}'); do kill -CONT "$_p" 2>/dev/null; kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk -v p="$PAT" 'index($0,p) && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1
rm -rf /work/cn1 /work/cn2 /work/cn3 /work/trig.lock /work/leader.pid
mkdir -p "$LOG_DIR"
for n in 1 2 3; do
  D=/work/cn$n
  mkdir -p $D/data $D/logs
  cp -r $DIST/conf $DIST/sbin $D/; [ -d $DIST/ext ] && cp -r $DIST/ext $D/; chmod +x $D/sbin/*.sh
  ln -s $DIST/lib $D/lib
  sed -i "s/^cn_internal_port=.*/cn_internal_port=$((22277 + (n-1)*10))/; s/^cn_consensus_port=.*/cn_consensus_port=$((22278 + (n-1)*10))/" $D/conf/iotdb-confignode.properties
done
BOOT_LOG="$LOG_DIR/boot_${MODE}_$(date +%s).log"
for n in 1 2 3; do
  ( cd /work/cn$n && ulimit -n "$FD_LIMIT" && exec setsid sbin/start-confignode.sh -p /work/cn$n.shpid ) < /dev/null >> "$BOOT_LOG" 2>&1 &
  for i in $(seq 1 120); do (exec 3<>/dev/tcp/127.0.0.1/$((22277 + (n-1)*10))) 2>/dev/null && break; sleep 1; done
done
BOOT_OK="no"
for i in $(seq 1 120); do
  c=$(ps -eo pid,args | awk -v p="$PAT" 'index($0,p) && /[j]ava/ && !/awk/' | wc -l)
  if [ "$c" = 3 ] && (exec 3<>/dev/tcp/127.0.0.1/22277) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/22287) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/22297) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk -v p="$PAT" 'index($0,p) && /[j]ava/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" >&2; exit 1; fi
sleep 3
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
