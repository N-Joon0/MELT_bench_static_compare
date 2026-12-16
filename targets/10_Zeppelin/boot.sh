#!/bin/bash
# 10_Zeppelin boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Zeppelin 0.12.0 server (ZEPPELIN-6256): every launch of the Spark interpreter runs SparkInterpreterLauncher.detectSparkScalaVersion in the server JVM, which starts `spark-submit --version`
# with its output redirected to a temp file (/tmp/zeppelin-spark*.out here /work/tmp) and never closes that stream. Second system: Spark 3.5.3 (scenarios/10_Zeppelin/fetch.sh) in local mode,
# conf/zeppelin-env.sh = SPARK_HOME, ZEPPELIN_PID_DIR, ZEPPELIN_LOG_DIR, ZEPPELIN_ADDR=0.0.0.0. Shipped heap (-Xmx1024m of zeppelin.sh). State (notebooks, run dir) is wiped at every boot;
# prepare.sh creates the note. BASELINE ONLY for now: aj / rm legs are added when the MELT side is built.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8080
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=zeppelin-0.12.0-bin-all
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
[ -d /work/spark-3.5.3-bin-hadoop3 ] || { echo "BOOT_FAILED: /work/spark-3.5.3-bin-hadoop3 missing (run scenarios/10_Zeppelin/fetch.sh)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/org.apache.zeppelin/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.zeppelin/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

cd "/work/$DIST" || exit 1
rm -rf /work/run /work/tmp notebook run logs
mkdir -p /work/run /work/tmp "$LOG_DIR" notebook
cat > conf/zeppelin-env.sh <<EOC
export JAVA_HOME=$JAVA_HOME
export SPARK_HOME=/work/spark-3.5.3-bin-hadoop3
export ZEPPELIN_PID_DIR=/work/run
export ZEPPELIN_LOG_DIR=$LOG_DIR
export ZEPPELIN_ADDR=0.0.0.0
export ZEPPELIN_NOTEBOOK_DIR=/work/$DIST/notebook
EOC
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT" && exec setsid bin/zeppelin.sh ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 240); do
  if [ "$(curl -s -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/api/version")" = "200" ]; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.zeppelin.server.ZeppelinServer/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -12 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
