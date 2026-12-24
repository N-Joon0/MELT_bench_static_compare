#!/bin/bash
# 67_ActiveMQ_6 prepare (inside the container, after the health check, before any trigger): two persistent STOMP SENDs of 240000 bytes fill the first journal file (600000-byte maxFileLength,
# preferedFileLength 524288); then the broker gets RLIMIT_FSIZE = 500000 bytes (prlimit), so that allocating the next journal file data-2 (setLength(524288)) throws IOException "File too large".
# Then wait until the JVM start-up is over (young GC count stable for 15 s): the Cleaner closes leaked fds at every collection.
set -u
P=$(ps -eo pid,args | awk '/activemq.home=/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no activemq process" >&2; exit 1; }
for i in 1 2; do python3 /scenario/driver/send.py pre$i || { echo "prepare: pre-fill $i failed" >&2; exit 1; }; done
# sessions-1 trigger (2026-12-23): fill data-1 to within 1.5 KB of maxFileLength (600000) before the fsize limit, so that every small send needs a rotation
J1=/work/apache-activemq-5.3.0/data/amq/journal/data-1
python3 /scenario/driver/send_many.py fill0 1 60000 >/dev/null || { echo "prepare: fill 60000 failed" >&2; exit 1; }
for i in $(seq 1 200); do
  [ -e /work/apache-activemq-5.3.0/data/amq/journal/data-2 ] && { echo "prepare: data-2 appeared while filling" >&2; exit 1; }
  sz=$(stat -c %s $J1); rem=$((600000 - sz))
  [ $rem -lt 1500 ] && break
  b=$((rem - 1400)); [ $b -gt 20000 ] && b=20000; [ $b -lt 100 ] && b=100
  python3 /scenario/driver/send_many.py fill$i 1 $b >/dev/null || { echo "prepare: fill $i failed" >&2; exit 1; }
done
echo "prepare: data-1 size $(stat -c %s $J1)"
prlimit --pid "$P" --fsize=500000:500000 || { echo "prepare: prlimit failed" >&2; exit 1; }
J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: journal $(ls /work/apache-activemq-5.3.0/data/amq/journal | tr '\n' ' '), fsize limit set, gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
