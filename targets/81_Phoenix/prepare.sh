#!/bin/bash
# 81_Phoenix prepare (inside the container, after the health check, before any trigger): create t2 + index i2 and the 100000 byte row 1 (Trig81 prep), then wait until the JVM start-up is over
# (young GC count stable for 15 s: the Cleaner closes leaked fds at every collection).
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin
CP="/work/conf:/work/apache-phoenix-4.14.1-HBase-1.4-bin/phoenix-4.14.1-HBase-1.4-client.jar"
export JAVA_TOOL_OPTIONS="-XX:+IgnoreUnrecognizedVMOptions"
run() { $J/java -cp "$CP" /scenario/driver/"$@" 2>&1 | grep -v 'INFO\|WARN\|DEBUG\|Picked up\|SLF4J\|log4j'; }
# the master port opens before the master has finished initialising: retry prep until it works
ok=no
for i in $(seq 1 40); do
  o=$(run Trig81.java prep)
  echo "$o" | tail -3
  if echo "$o" | grep -q "prep ok"; then ok=yes; break; fi
  sleep 3
done
[ "$ok" = yes ] || { echo "prepare: prep failed" >&2; exit 1; }
P=$(ps -eo pid,args | awk '/org.apache.hadoop.hbase.master.HMaster/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J/jstat -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
