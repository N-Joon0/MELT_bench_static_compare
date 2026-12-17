#!/bin/bash
# 50_Defold prepare (once after the health check, inside the container): wait until the JVM start-up is over (young GC count stable for 15 s) so that the fd count is steady.
set -u
J="${JDK_HOME:-/jdks/jdk25}/bin/jstat"
[ -x "$J" ] || J=/jdks/jdk25/bin/jstat
P=$(ps -eo pid,args | awk '/extender-2.12.1.jar/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no extender process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
