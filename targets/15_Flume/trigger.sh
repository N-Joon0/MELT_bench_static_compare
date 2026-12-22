#!/bin/bash
# 15_Flume (FLUME-234), inside the container: trigger.sh I ; one trigger = new node sink config, a fanout of K=20 seqfile sinks
# [ seqfile("file:///work/out/f<I>_1"), ..., seqfile("file:///work/out/f<I>_20") ], then one syslog line to port 5140 so that the sinks get an event.
# The reconfiguration closes the previous fanout; FanOutSink.close closes each of its 20 SeqfileEventSinks, and each LocalFSFileOutputStream keeps its
# FileOutputStream open (20 fds per trigger). Fanout since 2026-12-21 (user): with one sink per trigger, 1 session leaked about 70 fds between two young GCs
# (GC about every 6 min, about 5 s per trigger) and could not reach the limit; a manual check of 3 fanout configs gave 12 -> 32 -> 52 -> 72 fds on /work/out.
# Exit 0 when the node logged the 20th new sink.
set -u
I=$1
K=20
OUT=/logs/node.out
N0=$(grep -c "Node config sucessfully set" $OUT)
S=$(for k in $(seq 1 $K); do printf 'seqfile("file:///work/out/f%s_%d"), ' "$I" "$k"; done)
S="[ ${S%, } ]"
bash /scenario/shell.sh "exec config agent1 'syslogTcp(5140)' '$S'" > /work/tmp/cfg_$I.out 2>&1
for t in $(seq 1 60); do
  [ "$(grep -c "Node config sucessfully set" $OUT)" -gt "$N0" ] && break
  sleep 0.5
done
sleep 1
for t in 1 2 3 4 5; do
  echo "<13>Nov 20 08:05:00 host app: msg $I" > /dev/tcp/127.0.0.1/5140 && break
  sleep 1
done
for t in $(seq 1 20); do
  grep -q "constructed new seqfile event sink: file=file:/work/out/f${I}_$K\$" $OUT && exit 0
  sleep 0.5
done
echo "trigger $I: sink not constructed" >&2
exit 1
