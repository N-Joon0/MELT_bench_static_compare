#!/bin/bash
# 75_Storm boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Storm 1.2.4, logviewer daemon only (STORM-3203 family: the log page of a corrupt (empty) .gz worker log leaves one RandomAccessFile open per request, HTTP 500).
# BASELINE ONLY for now: aj / rm legs are added when the MELT side is built. Shipped logviewer heap (-Xmx128m). Started with python3 bin/storm.py logviewer (bin/storm has a python2 shebang).
# conf/storm.yaml gets storm.log.dir / storm.local.dir (the tree is shared, so the appended lines are written once). State and the two input files are recreated at every boot.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8000
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=apache-storm-1.2.4
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/storm.daemon.logviewer|logviewer/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/logviewer/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/data /work/logs /work/tmp
mkdir -p /work/data /work/logs/workers-artifacts/topo-1-1/6700 /work/tmp "$LOG_DIR"
: > /work/logs/workers-artifacts/topo-1-1/6700/worker.log.gz
printf 'hello\n' | gzip > /work/logs/workers-artifacts/topo-1-1/6700/ok.log.gz
C="/work/$DIST/conf/storm.yaml"
grep -q '^storm.log.dir:' "$C" || printf '\nstorm.log.dir: /work/logs\nstorm.local.dir: /work/data\n' >> "$C"
# ActiveProcessorCount=4 (user decision 2026-12-09, for the tuned concurrent trigger): on the 512-CPU host the logviewer Jetty pool is sized by CPU count (254-thread qtp pool filled by acceptors/selectors), so concurrent sessions wedge the server before any leak shows; evidence: 16-session run 2026-12-09 hung (run killed, no tuned.json; see memory melt_bench_file_baseline_2026-12-07). Serial boot works without it.
export JAVA_TOOL_OPTIONS=" -XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( cd "/work/$DIST" && ulimit -n "$FD_LIMIT" && exec setsid python3 bin/storm.py logviewer ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 90); do
  if (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/logviewer/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" >&2; exit 1; fi
sleep 2
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
