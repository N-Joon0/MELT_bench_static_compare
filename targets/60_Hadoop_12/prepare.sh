#!/bin/bash
# 60_Hadoop_12 prepare (inside the container, after the health check, before any trigger): wait until the JVM start-up of the NameNode is over (young GC count stable for 15 s: the Cleaner closes leaked fds at every collection).
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin
P=$(cat /work/pids/nn.pid)
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J/jstat -gc "$P" 2>/dev/null | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
