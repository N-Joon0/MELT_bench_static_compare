#!/bin/bash
# 49_MapFish prepare (inside the container, after the health check, before any trigger): wait until the JVM start-up is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at
# every collection, so triggers sent during the start-up GC phase leave no growth.
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/org.apache.catalina.startup.Bootstrap/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no tomcat process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
