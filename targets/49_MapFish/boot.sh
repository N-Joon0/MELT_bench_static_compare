#!/bin/bash
# 49_MapFish boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# MapFish Print 2.1.2 war on Apache Tomcat 9.0.98 (second system, scenarios/49_MapFish/fetch.sh), mapfish-print#143: PDFCustomBlocks.addBackground opens new PdfReader(backgroundPdf) for every print job and
# never closes it. The feature is off in the shipped config.yaml: boot.sh rebuilds webapps/print/config.yaml from config.yaml.orig with backgroundPdf: /work/bg.pdf in the mainPage of layout
# "A4 portrait", and writes a minimal PDF to /work/bg.pdf (driver/make_bg.py). Shipped heap (Tomcat default, no -Xmx). BASELINE ONLY for now: aj / rm legs are added when the MELT side is built.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8080
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=apache-tomcat-9.0.98
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/org.apache.catalina.startup.Bootstrap/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.catalina.startup.Bootstrap/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

cd "/work/$DIST" || exit 1
C=webapps/print/config.yaml
[ -f $C.orig ] || cp $C $C.orig
sed '0,/^    mainPage:$/s##    mainPage:\n      backgroundPdf: /work/bg.pdf#' $C.orig > $C
grep -q 'backgroundPdf: /work/bg.pdf' $C || { echo "BOOT_FAILED: config.yaml edit did not apply" >&2; exit 1; }
rm -rf /work/tmp work temp logs
mkdir -p /work/tmp "$LOG_DIR" temp
python3 /scenario/driver/make_bg.py /work/bg.pdf
export CATALINA_OPTS=" -Djava.io.tmpdir=/work/tmp"
export CATALINA_OUT="$LOG_DIR/catalina.out" CATALINA_TMPDIR=/work/tmp
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT" && exec setsid bin/catalina.sh run ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  if [ "$(curl -s -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/print/pdf/info.json")" = "200" ]; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.catalina.startup.Bootstrap/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -12 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
