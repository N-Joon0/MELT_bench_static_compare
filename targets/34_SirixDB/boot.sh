#!/bin/bash
# 34_SirixDB boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# SirixDB REST API 1.0.0-beta6 (sirixdb/sirix#1109) on JDK 25 (the fat jar is built with --enable-preview for Java 25; JDK_HOME is the JDK 25 of the image, /usr/lib/jvm/java-25-openjdk-amd64): NodeStorageEngineWriter.close() never
# closes the FileChannelWriter, so every write transaction leaves its three FileChannels (revisions, data, beacon) open. Dev mode of docs/QUICKSTART.md: plain http on 9443, auth.mode none (no
# Keycloak), JVM flags of the quickstart (-Xms256m -Xmx2g ...). State (/work/home/sirix-data) is wiped at every boot; prepare.sh creates database mydb / resource products.
# BASELINE ONLY for now: aj / rm legs are added when the MELT side is built.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=9443
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-25-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/sirix-rest-api/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/sirix-rest-api/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/home /work/tmp
mkdir -p /work/home /work/tmp "$LOG_DIR"
cp /scenario/driver/sirix-dev-conf.json /work/sirix-dev-conf.json
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (failed to create a child event loop, Too many open files); results/boot_noapc_2026-12-08/34_SirixDB_base.json.
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
cd /work || exit 1
( ulimit -n "$FD_LIMIT" && exec setsid "$JAVA_HOME/bin/java" -Xms256m -Xmx2g -XX:MaxDirectMemorySize=2g --enable-preview --enable-native-access=ALL-UNNAMED \
    --add-modules=jdk.incubator.vector --add-exports=java.base/jdk.internal.ref=ALL-UNNAMED --add-exports=java.base/sun.nio.ch=ALL-UNNAMED \
    --add-exports=jdk.unsupported/sun.misc=ALL-UNNAMED --add-opens=java.base/java.lang=ALL-UNNAMED --add-opens=java.base/java.lang.reflect=ALL-UNNAMED \
    --add-opens=java.base/java.io=ALL-UNNAMED --add-opens=java.base/java.util=ALL-UNNAMED -Duser.home=/work/home -Djava.io.tmpdir=/work/tmp \
    -jar /work/sirix-rest-api-1.0.0-beta6-fat.jar -conf /work/sirix-dev-conf.json ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/sirix-rest-api/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -12 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
