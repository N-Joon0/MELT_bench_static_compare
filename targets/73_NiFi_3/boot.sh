#!/bin/bash
# 73_NiFi_3 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache NiFi 0.2.1 (NIFI-888): validating an EncryptContent processor with a PGP public key ring opens the key ring file each time and never closes it (OpenPGPKeyBasedEncryptor.getPublicKey).
# BASELINE ONLY for now: aj / rm legs are added when the MELT side is built. Shipped bootstrap heap (-Xms512m -Xmx512m); nifi.flowfile.repository.partitions 256 -> 16 (nofile 1024), as in the survey.
# bin/nifi.sh run = bootstrap + child JVM in the foreground (setsid in the background here). State (repositories, flow) is wiped at every boot; prepare.sh creates the processor.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8080
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=nifi-0.2.1
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/org.apache.nifi/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.nifi/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

cd "/work/$DIST" || exit 1
sed -i 's/^nifi.flowfile.repository.partitions=.*/nifi.flowfile.repository.partitions=16/' conf/nifi.properties
rm -f bin/nifi.pid bin/nifi.status bin/.nifi.lock
rm -rf database_repository flowfile_repository content_repository provenance_repository work logs conf/flow.xml.gz /work/tmp /work/keys
mkdir -p /work/tmp /work/keys "$LOG_DIR"
cp /scenario/driver/pubring.gpg /work/keys/pubring.gpg
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT" && exec setsid bin/nifi.sh run ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 240); do
  if [ "$(curl -s -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/nifi-api/controller")" = "200" ]; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.nifi.NiFi/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -12 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
