#!/bin/bash
# 27_IoTDB trigger: one leader change of the ConfigNode group. Freeze the current leader JVM (SIGSTOP) until another ConfigNode becomes leader (its directory fd count rises by 2: ProcedureInfo.load
# + ProcedureStore.load Files.list streams, IOTDB-5118), then SIGCONT. The current leader = the JVM with the highest directory fd count. Serialised with flock (concurrent sessions queue).
set -u
exec 9>/work/trig.lock
flock 9
PIDS=$(ps -eo pid,args | awk '/org.apache.iotdb.confignode.service.ConfigNode/ && /[j]ava/ && !/awk/ {print $1}' | sort -n | tr '\n' ' ')
dirs() { n=0; for f in /proc/$1/fd/*; do [ -d "$f" ] && n=$((n+1)); done; echo $n; }
declare -A before
leader=""; best=-1
for p in $PIDS; do d=$(dirs $p); before[$p]=$d; if [ "$d" -gt "$best" ]; then best=$d; leader=$p; fi; done
# Ties are possible (an earlier leader keeps its fds): the leader is the JVM recorded by the previous election, the highest directory fd count only seeds the first one.
if [ -s /work/leader.pid ] && kill -0 "$(cat /work/leader.pid)" 2>/dev/null; then leader=$(cat /work/leader.pid); fi
[ -n "$leader" ] || { echo "no ConfigNode"; exit 1; }
kill -STOP $leader
newl=""
for t in $(seq 1 60); do
  sleep 1
  for p in $PIDS; do
    [ "$p" = "$leader" ] && continue
    [ "$(dirs $p)" -gt "${before[$p]}" ] && newl=$p
  done
  [ -n "$newl" ] && break
done
kill -CONT $leader
sleep 3
if [ -n "$newl" ]; then echo "$newl" > /work/leader.pid; echo "election done old=$leader new=$newl"; exit 0; fi
echo "no new leader within 60 s"; exit 1
