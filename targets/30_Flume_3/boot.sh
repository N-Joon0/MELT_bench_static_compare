#!/bin/bash
# 30_Flume_3 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Flume 1.7.0 agent (FLUME-2905): NetcatSource.start() opens a ServerSocketChannel (NetcatSource.java L165) and, when bind() fails ("Address already in use"),
# throws FlumeException without closing it. LifecycleSupervisor.MonitorRunnable calls start() again every 3 s with no cap, so every failed start leaks one
# unbound ServerSocketChannel fd (ServerSocketChannelImpl has no Cleaner on JDK 11: the fd stays until the process ends).
# Setup (survey R06-14): agent a1 = netcat source s0 on 127.0.0.1:44440 (health port), memory channel c1, logger sink k1, config /work/run/flconf/a1.conf
# (the agent polls it every 30 s and reloads it). The leak condition is created once by prepare.sh: a separate process (driver/busy_ports.py) holds NT ports
# 44441.., and a config reload adds NT netcat sources on them. trigger.sh = wait for one supervisor retry round (NT failed starts, NT leaked fds).
# Deviations from shipped defaults: none for the JVM (bin/flume-ng JAVA_OPTS -Xmx20m, shipped GC, no flume-env.sh in the conf dir; the survey's step E heap
# -Xms16g/-Xmx16g/-Xmn12g is NOT used). Agent config written by us (as in the survey). The log file name is per boot (-Dflume.log.file=flume_<mode>_<ts>.log,
# shipped log4j.properties otherwise) so that a previous run's EMFILE lines never sit in the file of a new run; its path is in /work/run/flume_log_path.
# State (/work/run, /work/tmp) is wiped at every boot; the previous port holder is stopped.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-flume-1.7.0-bin
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '((/org.apache.flume.node.Application/ && /java/) || /busy_ports.py/) && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '((/org.apache.flume.node.Application/ && /java/) || /busy_ports.py/) && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run/flconf /work/tmp "$LOG_DIR"
cp "/work/$DIST/conf/log4j.properties" /work/run/flconf/
cat > /work/run/flconf/a1.conf <<EOC
a1.sources = s0
a1.channels = c1
a1.sinks = k1
a1.sources.s0.type = netcat
a1.sources.s0.bind = 127.0.0.1
a1.sources.s0.port = 44440
a1.sources.s0.channels = c1
a1.channels.c1.type = memory
a1.channels.c1.capacity = 1000
a1.sinks.k1.type = logger
a1.sinks.k1.channel = c1
EOC
export JAVA_TOOL_OPTIONS="-Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/agent_${MODE}_${TS}.out"
FLOG="flume_${MODE}_${TS}.log"
echo "$LOG_DIR/$FLOG" > /work/run/flume_log_path
( cd "/work/$DIST"; ulimit -n "$FD_LIMIT"; [ ${#OPTS[@]} -eq 0 ] || export JDK_JAVA_OPTIONS="${OPTS[*]}"
  exec setsid bin/flume-ng agent -n a1 -c /work/run/flconf -f /work/run/flconf/a1.conf -Dflume.log.dir="$LOG_DIR" -Dflume.log.file="$FLOG" ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 90); do
  (exec 3<>/dev/tcp/127.0.0.1/44440) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.flume.node.Application/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
