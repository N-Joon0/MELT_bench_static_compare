#!/bin/bash
# 22_Jenkins boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Jenkins 2.263.2 (war): DirectoryBrowserSupport.serveFile leaves one fd on the served file open per request (the file is a static file of userContent/).
# BASELINE ONLY for now (stage "file targets, baseline first"): aj / rm legs are added when the MELT side of this target is built (no melt.json yet).
# Shipped JVM heap policy (no -Xmx); no ActiveProcessorCount flag (boot test 2026-12-08: starts without it). JENKINS_HOME is wiped at every boot; userContent/icon.png (3000 bytes) is the file the trigger fetches.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8080
LOG_DIR=/logs
JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/jenkins.war/ && !/awk/ && !/boot.sh/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/jenkins.war/ && !/awk/ && !/boot.sh/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run/jh/userContent /work/tmp "$LOG_DIR"
# fixed pseudo-random bytes (seeded), the same file as in MELT_bench (02ab19a): every boot serves the same content (2027-01-01; before: 3000 bytes of /dev/urandom)
python3 -c "import random,sys; r=random.Random(22); sys.stdout.buffer.write(bytes(r.getrandbits(8) for _ in range(3000)))" > /work/run/jh/userContent/icon.png
export JENKINS_HOME=/work/run/jh
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
CMD=("$JAVA_HOME/bin/java" -Djava.io.tmpdir=/work/tmp -Djenkins.install.runSetupWizard=false -jar /work/jenkins.war "--httpPort=$PORT")
( cd /work/run && ulimit -n "$FD_LIMIT" && exec setsid "${CMD[@]}" ) < /dev/null >> "$BOOT_LOG" 2>&1 &
SERVER_PID=$!
BOOT_OK="no"
for i in $(seq 1 240); do
  if [ "$(curl -s -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/login")" = "200" ]; then BOOT_OK="yes"; break; fi
  kill -0 "$SERVER_PID" 2>/dev/null || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; kill -9 "$SERVER_PID" 2>/dev/null; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
