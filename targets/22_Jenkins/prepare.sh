#!/bin/bash
# 22_Jenkins prepare (inside the container, after the health check, before any trigger): wait until the JVM start-up is over. Jenkins keeps loading after /login answers; its G1 collects
# (48 young GCs, 62 concurrent cycles in the first seconds) and every collection closes the fds of the unreachable leaked streams (Cleaner), so triggers sent in that phase
# leave no growth (seen: 1500 triggers, growth 0). The wait ends when the young GC count has not changed for 15 s (at most 180 s).
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/jenkins.war/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no jenkins process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
