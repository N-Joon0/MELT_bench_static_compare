#!/bin/bash
# 27_IoTDB prepare (inside the container, after the health check, before any trigger): wait until the three ConfigNodes have formed the group and one of them has run ProcedureExecutor.init
# (the leader holds the first directory fds), then wait until the JVM start-up is over (young GC count of cn1 stable for 15 s).
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin
dirs() { n=0; for f in /proc/$1/fd/*; do [ -d "$f" ] && n=$((n+1)); done; echo $n; }
PIDS=$(ps -eo pid,args | awk '/org.apache.iotdb.confignode.service.ConfigNode/ && /[j]ava/ && !/awk/ && !/prepare.sh/ {print $1}' | sort -n | tr '\n' ' ')
ok=no
for i in $(seq 1 180); do
  m=0; for p in $PIDS; do d=$(dirs $p); [ "$d" -gt "$m" ] && m=$d; done
  [ "$m" -ge 2 ] && { ok=yes; break; }
  sleep 1
done
[ "$ok" = yes ] || { echo "prepare: no leader with procedure directory fds after 180 s" >&2; exit 1; }
for p in $PIDS; do echo "pid $p fds $(ls /proc/$p/fd | wc -l) dirs $(dirs $p)"; done
P=$(echo $PIDS | awk '{print $1}')
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J/jstat -gc "$P" 2>/dev/null | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
