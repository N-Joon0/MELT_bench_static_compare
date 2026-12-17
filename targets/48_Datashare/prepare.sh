#!/bin/bash
# 48_Datashare prepare (inside the container, after the health check, before any trigger): write /work/run/pairs.txt = one "<embedded document id> <root document id>" line per root zip (the
# trigger pops one line per request), then wait until the JVM start-up of the Datashare server is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at every collection.
set -u
mkdir -p /work/run
python3 /scenario/driver/make_pairs.py /work/run/pairs.txt > /work/tmp/pairs.out 2>&1 || { echo "prepare: make_pairs failed: $(tail -3 /work/tmp/pairs.out)" >&2; exit 1; }
[ "$(wc -l < /work/run/pairs.txt)" -ge 500 ] || { echo "prepare: only $(wc -l < /work/run/pairs.txt) root documents found" >&2; exit 1; }
J=${JDK_HOME:-/usr/lib/jvm/java-21-openjdk-amd64}/bin/jstat
[ -x "$J" ] || J=/usr/lib/jvm/java-21-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/datashare-dist/ && /java/ && /LOCAL/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no datashare process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: $(wc -l < /work/run/pairs.txt) roots, gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
