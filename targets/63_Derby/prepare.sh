#!/bin/bash
# 63_Derby prepare (inside the container, after the health check, before any trigger): create the database db1 with the first session (create=true; the session leaves one trace fd, as in the
# survey's warm-up), then wait until the JVM start-up is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at every collection, so triggers sent during the start-up GC
# phase leave no growth.
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin
echo "connect 'jdbc:derby://localhost:1527/db1;create=true'; values 1; exit;" | $J/java -XX:ActiveProcessorCount=2 -jar /work/db-derby-10.8.1.2-bin/lib/derbyrun.jar ij | grep -q 'ij>' \
  || { echo "prepare: creating db1 failed" >&2; exit 1; }
P=$(ps -eo pid,args | awk '/derbyrun.jar/ && /server/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no derby server process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J/jstat -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
