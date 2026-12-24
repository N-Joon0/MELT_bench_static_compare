#!/bin/bash
# 67_ActiveMQ_6 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache ActiveMQ 5.3.0 (AMQ-2478): kaha.impl.async.DataFile.openRandomAccessFile(true) opens the RandomAccessFile of the next journal file and setLength() throws (disk full / file size limit):
# the RandomAccessFile stays open. The AMQ store is the code with the bug (the shipped default is kahaDB), so conf/activemq.xml is edited at every boot from activemq.xml.orig:
# amqPersistenceAdapter with maxFileLength 600000, stomp connector 61613, queue producerFlowControl=false. Shipped option line of bin/activemq (-Xmx512M ...) kept.
# BASELINE ONLY for now: aj / rm legs are added when the MELT side is built. State (data/) is wiped at every boot.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=61613
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-activemq-5.3.0
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/activemq.home=/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/activemq.home=/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

cd "/work/$DIST" || exit 1
C=conf/activemq.xml
[ -f $C.orig ] || cp $C $C.orig
sed -e 's#<kahaDB directory="${activemq.base}/data/kahadb"/>#<amqPersistenceAdapter directory="${activemq.base}/data/amq" maxFileLength="600000"/>#' \
    -e 's#<policyEntry queue=">" producerFlowControl="true" memoryLimit="1mb">#<policyEntry queue=">" producerFlowControl="false" memoryLimit="1mb">#' \
    -e 's#\(<transportConnector name="openwire" uri="tcp://0.0.0.0:61616"/>\)#\1\n            <transportConnector name="stomp" uri="stomp://0.0.0.0:61613"/>#' $C.orig > $C
grep -q amqPersistenceAdapter $C && grep -q 'stomp://' $C || { echo "BOOT_FAILED: conf edit did not apply" >&2; exit 1; }
rm -rf data /work/tmp
mkdir -p data /work/tmp "$LOG_DIR"
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT" && exec setsid bin/activemq ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/activemq.home=/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" >&2; exit 1; fi
sleep 3
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
