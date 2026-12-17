#!/bin/bash
# 65_ServiceMix boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache ServiceMix 3.4.0 (SM-2153): every JMX remote login (JAAS PropertiesLoginModule.login) opens conf/users-passwords.properties and conf/groups.properties and never closes them.
# BASELINE ONLY for now: aj / rm legs are added when the MELT side is built. bin/servicemix refuses JDK 9+ because of -Djava.endorsed.dirs, so a launcher copy bin/servicemix.j11 without
# those two lines is made at every boot (the directory lib/endorsed does not exist). Shipped heap (-Xms128M -Xmx512M). The launcher raises the soft nofile limit to the hard limit, which
# is the value given here. Foreground launcher in a new session.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=1099
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-servicemix-3.4.0
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/org.codehaus.classworlds.Launcher/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.codehaus.classworlds.Launcher/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

cd "/work/$DIST" || exit 1
rm -rf data/servicemix /work/tmp
mkdir -p /work/tmp data "$LOG_DIR"
sed '/^ *-Djava.endorsed.dirs=/d' bin/servicemix > bin/servicemix.j11
export JAVA_TOOL_OPTIONS=" -Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT" && exec setsid bash bin/servicemix.j11 ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 180); do
  if (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.codehaus.classworlds.Launcher/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -12 "$BOOT_LOG" >&2; exit 1; fi
sleep 5
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
