#!/bin/bash
# 68_Derby_2 prepare (inside the container, after the health check, before any trigger): create the database lobdb with table c and one 20000-char Clob row (driver/ClobUpd.java init), then
# wait until the JVM start-up is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at every collection, so triggers sent during the start-up GC phase leave no growth.
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin
$J/java -XX:ActiveProcessorCount=2 -cp /work/db-derby-10.4.2.0-bin/lib/derbyclient.jar /scenario/driver/ClobUpd.java init > /work/tmp/prep.out 2>&1
grep -q "init ok" /work/tmp/prep.out || { echo "prepare: init failed: $(tail -3 /work/tmp/prep.out)" >&2; exit 1; }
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
