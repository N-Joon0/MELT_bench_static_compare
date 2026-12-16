#!/bin/bash
# Restart the Artemis broker of the boot (same fd limit, same environment); exit 0 when "Server is now live" appears, 1 otherwise. Used by trigger.sh.
set -u
STATE=/work/run
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64
. "$STATE/env.sh"
FD_LIMIT="$(cat "$STATE/fdlimit")"
pkill -TERM -f "org.apache.activemq.artemis.boot.Artemis" >/dev/null 2>&1
for _w in $(seq 1 60); do pgrep -f "org.apache.activemq.artemis.boot.Artemis" >/dev/null 2>&1 || break; sleep 1; done
pkill -9 -f "org.apache.activemq.artemis.boot.Artemis" >/dev/null 2>&1
sleep 1
export JAVA_TOOL_OPTIONS="-XX:+IgnoreUnrecognizedVMOptions -XX:ActiveProcessorCount=4"
L="/logs/restart_$(date +%s%N).log"
( ulimit -n "$FD_LIMIT"; exec setsid "$STATE/broker/bin/artemis" run ) < /dev/null >> "$L" 2>&1 &
P=$!
for i in $(seq 1 120); do
  grep -q "AMQ221007: Server is now live" "$L" 2>/dev/null && { echo "live after $i s"; exit 0; }
  kill -0 "$P" 2>/dev/null || break
  sleep 1
done
echo "broker did not come up (see $L)" >&2
tail -5 "$L" >&2
exit 1
