#!/bin/bash
# 11_Wookie prepare (inside the container, after the health check, before any trigger): wait until the JVM start-up is over. Wookie keeps initialising (Derby, widget import) after the port opens; its G1 collects
# (shipped JVM heap, collections are frequent early on) and every collection closes the fds of the unreachable leaked streams (Cleaner), so triggers sent in that phase
# leave no growth. The wait ends when the young GC count has not changed for 15 s (at most 180 s).
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/org.apache.wookie.server.Start/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no wookie process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
