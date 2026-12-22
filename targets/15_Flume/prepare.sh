#!/bin/bash
# 15_Flume prepare (inside the container, after the health check, before any trigger): wait until the node has registered at the master and accepts a config (trigger 0), then wait until the JVM
# start-up is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at every collection.
set -u
ok=no
for k in $(seq 1 30); do
  bash /scenario/trigger.sh 0 && { ok=yes; break; }
  sleep 2
done
[ "$ok" = yes ] || { echo "prepare: first config did not reach the node" >&2; exit 1; }
J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/com.cloudera.flume.agent.FlumeNode/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no flume node process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
