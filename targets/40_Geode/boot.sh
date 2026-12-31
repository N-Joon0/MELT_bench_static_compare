#!/bin/bash
# 40_Geode boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Geode 1.14.3 on JDK 11 (GEODE-9819, lead R08-04): CacheClientNotifier.registerClientInternal answers a subscription (server-to-client) handshake whose durable-client-id is already
# held by a running durable client with REPLY_EXCEPTION_DUPLICATE_DURABLE_CLIENT ("Duplicate durable clients are not allowed") and returns without closing the accepted socket (fixed in
# 1.14.4: socket.close() after the reply). One rejected duplicate durable registration = one leaked socket fd in the server.
# Setup as in the survey: gfsh `start locator --name=loc --port=10334` and `start server --name=s1 --server-port=40404 --locators=localhost[10334]`, then gfsh `create region --name=r1
# --type=REPLICATE`. The durable clients (one holder + one rejected duplicate per trigger) live in the sidecar_java driver of the generator (driver/DupDurableDriver.java).
# ONLY the server s1 is the leaking JVM: it alone is started from the tree of the mode (woven geode-core, RM agent) and carries the marker -Dmelt.node=s1 (process_match); the locator is a
# dependency JVM started from the pristine tree without EMFILE notes. Both run with the fd limit of the leg (1024).
# Deviations from shipped defaults: none. Heap and GC: gfsh adds no heap or GC flag when --initial-heap/--max-heap are not given, so the JVM default applies (G1, 1/64 .. 1/4 of RAM).
# No ActiveProcessorCount flag (the boot at nofile 1024 works without it on the 512-CPU host). Only -Djava.io.tmpdir=/work/tmp (JAVA_TOOL_OPTIONS) and the marker -Dmelt.node=<name>.
# State is wiped at every boot. gfsh returns after `start locator` / `start server`; the JVMs it launches inherit the limit of the subshell.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
PRISTINE=/work/apache-geode-1.14.3
DIST=apache-geode-1.14.3
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# JVMs of an earlier boot may still run in this container: stop them and wait until they are gone
for _p in $(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/data /work/tmp
mkdir -p /work/data/loc /work/data/s1 /work/tmp "$LOG_DIR"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
SRV="start server --name=s1 --dir=/work/data/s1 --server-port=40404 --locators=localhost[10334] --J=-Dmelt.node=s1"
for o in "${OPTS[@]}"; do SRV="$SRV --J=$o"; done      # every JVM option of the leg goes to the server through gfsh --J
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
( ulimit -n "$FD_LIMIT"; unset EMFILE_NOTE_FILE; cd /work/data/loc && exec setsid "$PRISTINE/bin/gfsh" -e "start locator --name=loc --port=10334 --dir=/work/data/loc --J=-Dmelt.node=loc" ) < /dev/null >> "$BOOT_LOG" 2>&1
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/10334) 2>/dev/null && break; sleep 1; done
# The gfsh client that starts s1 runs from the leg tree, so it loads the woven (and RM-instrumented) geode-core too and needs the aspect runtime (and RM's classes) on its boot
# class path, else "NoClassDefFoundError: org/aspectj/lang/Signature". It gets no RM agent; its aspect / RM output goes to /work/tmp, not to the run's logs. It exits after `start server`.
GFSH_ARGS=""
[ "$MODE" = "baseline" ] || GFSH_ARGS="-Xbootclasspath/a:$M/melt-aj.jar:$M/aspectjrt.jar -Dmelt.aj.log=/work/tmp/gfsh_client_aj.bin -DLOG_BASE=/work/tmp -DLOG_NAME=gfsh_client_rm.log"
( ulimit -n "$FD_LIMIT"; export JAVA_ARGS="$GFSH_ARGS"; cd /work/data/s1 && exec setsid "/work/$DIST/bin/gfsh" -e "$SRV" ) < /dev/null >> "$BOOT_LOG" 2>&1
BOOT_OK="no"
for i in $(seq 1 120); do
  (exec 3<>/dev/tcp/127.0.0.1/40404) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/melt.node=s1/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -15 "$BOOT_LOG" >&2; exit 1; fi
# region r1 of the survey (the holder durable client registers interest in it); gfsh of the pristine tree, client JVM only, exits afterwards
( cd /work/tmp && "$PRISTINE/bin/gfsh" -e "connect --locator=localhost[10334]" -e "create region --name=r1 --type=REPLICATE" ) < /dev/null >> "$BOOT_LOG" 2>&1
grep -q 'r1" created on' "$BOOT_LOG" || { echo "BOOT_FAILED: create region r1" >&2; tail -15 "$BOOT_LOG" >&2; exit 1; }
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
