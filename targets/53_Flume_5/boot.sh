#!/bin/bash
# 53_Flume_5 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Flume 1.4.0 agent (FLUME-2208): with flume.monitoring.type=http the agent starts HTTPMetricsServer, a Jetty 6 server with the default bio SocketConnector; every HTTP/1.0 request
# to /metrics leaves its accepted socket open (1 socket fd per poll). Survey setup: agent a1 with a netcat source on 127.0.0.1:44444, a memory channel and a logger sink
# (/work/run/flconf/a1.conf), monitoring on port 34545. Shipped heap (bin/flume-ng JAVA_OPTS -Xmx20m, no flume-env.sh). State is wiped at every boot.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
# RM javaagent). The leg options go through JDK_JAVA_OPTIONS (launcher options such as --add-opens are allowed there; flume-ng takes only -D/-X arguments).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-flume-1.4.0-bin
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/org.apache.flume.node.Application/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.flume.node.Application/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run/flconf /work/tmp "$LOG_DIR"
cp "/work/$DIST/conf/log4j.properties" /work/run/flconf/
cat > /work/run/flconf/a1.conf <<EOC
a1.sources = r1
a1.channels = c1
a1.sinks = k1
a1.sources.r1.type = netcat
a1.sources.r1.bind = 127.0.0.1
a1.sources.r1.port = 44444
a1.sources.r1.channels = c1
a1.channels.c1.type = memory
a1.sinks.k1.type = logger
a1.sinks.k1.channel = c1
EOC
export JAVA_TOOL_OPTIONS="-Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/agent_${MODE}_${TS}.out"
( cd "/work/$DIST"; ulimit -n "$FD_LIMIT"; [ ${#OPTS[@]} -eq 0 ] || export JDK_JAVA_OPTIONS="${OPTS[*]}"
  exec setsid bin/flume-ng agent -n a1 -c /work/run/flconf -f /work/run/flconf/a1.conf -Dflume.monitoring.type=http -Dflume.monitoring.port=34545 -Dflume.log.dir="$LOG_DIR" ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 90); do
  (exec 3<>/dev/tcp/127.0.0.1/34545) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.flume.node.Application/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
