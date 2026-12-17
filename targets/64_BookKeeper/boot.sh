#!/bin/bash
# 64_BookKeeper boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache BookKeeper 4.2.0 bookie (BOOKKEEPER-554: LedgerCacheImpl.flushLedger relocation loop calls getFileInfo(l, null) = fi.use() for every dirty ledger and never fi.release()).
# Needs two ledger directories: /dev/shm/bkl (tmpfs, filled by prepare.sh so the bookie reports the dir full and sets shouldRelocateIndexFile) and /work/bk/ledger. ZooKeeper 3.4.3 comes from the bookie lib/.
# CUSTOM from 2026-12-14: openFileLimit=5000 in driver/conf/bk_server.conf (shipped default 900 caps the leak at fd ~940). Shipped bookie settings otherwise (no flushInterval tuning of the survey). BASELINE ONLY for now. State is wiped at every boot. Boot test without ActiveProcessorCount first (rule 2026-12-08).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=/work/bookkeeper-server-4.2.0
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
for _p in $(ps -eo pid,args | awk '/BookieServer|ZooKeeperServerMain/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/BookieServer|ZooKeeperServerMain/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1
rm -rf /work/bk /work/zkdata /work/tmp /work/logs /work/conf /dev/shm/bkl /dev/shm/fill
mkdir -p /work/bk/journal /work/bk/ledger /work/zkdata /work/tmp /work/logs /dev/shm/bkl "$LOG_DIR"
cp -r /scenario/driver/conf /work/conf
BOOT_LOG="$LOG_DIR/boot_${MODE}_$(date +%s).log"
( cd /work && ulimit -n "$FD_LIMIT" && exec setsid java -Djava.io.tmpdir=/work/tmp -Dlog4j.configuration=file:/work/conf/log4j.shell.properties -cp "$DIST/lib/*" org.apache.zookeeper.server.ZooKeeperServerMain 2181 /work/zkdata ) < /dev/null >> "$BOOT_LOG" 2>&1 &
for i in $(seq 1 30); do (exec 3<>/dev/tcp/127.0.0.1/2181) 2>/dev/null && break; sleep 1; done
( cd /work && export BOOKIE_CONF=/work/conf/bk_server.conf BOOKIE_LOG_CONF=/work/conf/log4j.shell.properties BOOKIE_LOG_DIR=/work/logs BOOKIE_EXTRA_OPTS="-Djava.io.tmpdir=/work/tmp" && bash "$DIST/bin/bookkeeper" shell metaformat -n -f ) < /dev/null >> "$BOOT_LOG" 2>&1
( cd /work && export BOOKIE_CONF=/work/conf/bk_server.conf BOOKIE_LOG_CONF=/work/conf/log4j.properties BOOKIE_LOG_DIR=/work/logs BOOKIE_EXTRA_OPTS="-Djava.io.tmpdir=/work/tmp" && ulimit -n "$FD_LIMIT" && exec setsid bash "$DIST/bin/bookkeeper" bookie ) < /dev/null > /work/logs/bk.out 2>&1 &
BOOT_OK="no"
for i in $(seq 1 90); do
  if (exec 3<>/dev/tcp/127.0.0.1/3181) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/BookieServer/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" /work/logs/bk.out >&2; exit 1; fi
sleep 2
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
