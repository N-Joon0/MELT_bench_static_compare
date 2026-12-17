#!/bin/bash
# 64_BookKeeper prepare (inside the container, after the health check, before any trigger): fill the /dev/shm ledger directory (disk full event of the bookie's ledger-dir monitor, once per
# directory: shouldRelocateIndexFile becomes true), wait for the monitor to see it, then wait until the JVM start-up is over (young GC count stable for 15 s: the Cleaner closes leaked fds at every collection).
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin
mkdir -p /work/tmp/trigcls
$J/javac -d /work/tmp/trigcls -cp "/work/bookkeeper-server-4.2.0/lib/*:/work/bookkeeper-server-4.2.0/bookkeeper-server-4.2.0.jar" /scenario/driver/BkTrig.java || exit 1
dd if=/dev/zero of=/dev/shm/fill bs=1M count=62 2>/dev/null
df /dev/shm | tail -1
for i in $(seq 1 60); do grep -qi "full\|diskFull\|relocat" /work/logs/bk.out /work/logs/*.log 2>/dev/null && break; sleep 1; done
sleep 15
grep -i "full\|relocat" /work/logs/bk.out | head -3 | cut -c1-200
P=$(ps -eo pid,args | awk '/BookieServer/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J/jstat -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
