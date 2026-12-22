#!/bin/bash
# 27_IoTDB prepare (inside the container, after the health check, before any trigger): wait until the three ConfigNodes have formed the group, i.e. the
# leader answers showConfigNodes (the call behind `show confignodes`, driver/scn.sh) and both followers are Running in its list (the leader has finished
# its start-up, ProcedureExecutor.init included). Leader detection does not use the leaked directory fds (the upstream-fix oracle removes them).
# Then wait until the JVM start-up is over (young GC count of cn1 stable for 15 s).
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin
dirs() { n=0; for f in /proc/$1/fd/*; do [ -d "$f" ] && n=$((n+1)); done; echo $n; }
PIDS=$(ps -eo pid,args | awk '/org.apache.iotdb.confignode.service.ConfigNode/ && /[j]ava/ && !/awk/ && !/prepare.sh/ {print $1}' | sort -n | tr '\n' ' ')
out=$(bash /scenario/driver/scn.sh 180 - 2 22277 22287 22297) || { echo "prepare: no leader with two Running followers after 180 s: $out" >&2; exit 1; }
echo "$out"
L=$(echo "$out" | awk '/^LEADER/ {print $2}')
P_L=""; for p in $PIDS; do [ "$(readlink /proc/$p/cwd)" = "/work/cn$(( (L - 22277) / 10 + 1 ))" ] && P_L=$p; done
[ -n "$P_L" ] && echo "$P_L" > /work/leader.pid
for p in $PIDS; do echo "pid $p cwd $(readlink /proc/$p/cwd) fds $(ls /proc/$p/fd | wc -l) dirs $(dirs $p)"; done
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
