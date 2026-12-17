#!/bin/bash
# 20_Flume_2 prepare (inside the container, after the health check, before any trigger): push the node config tail("/work/tail/t.log") -> null through the flume shell and wait until the node has
# applied it, then wait until the JVM start-up is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at every collection.
set -u
OUT=/logs/node.out
ok=no
for k in $(seq 1 30); do
  N0=$(grep -c "Node config sucessfully set" $OUT)
  bash /scenario/shell.sh "exec config agent1 'tail(\"/work/tail/t.log\")' 'null'" > /work/tmp/cfg0.out 2>&1
  for t in $(seq 1 30); do [ "$(grep -c "Node config sucessfully set" $OUT)" -gt "$N0" ] && { ok=yes; break; }; sleep 0.5; done
  [ "$ok" = yes ] && break
  sleep 2
done
[ "$ok" = yes ] || { echo "prepare: tail config did not reach the node" >&2; tail -3 /work/tmp/cfg0.out >&2; exit 1; }
sleep 3
J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/com.cloudera.flume.agent.FlumeNode/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no flume node process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
