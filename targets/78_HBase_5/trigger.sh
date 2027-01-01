#!/bin/bash
# 78_HBase_5 one trigger (exec adapter, inside the target container), as the survey's trig.sh: graceful stop (kill TERM) of RegionServer rs1; the master expires it and rs2 claims
# rs1's replication queue of peer 1 as a RecoveredReplicationSource (rs2 waits replication.sleep.before.failover = shipped 30 s + random 0-30 s first); wait until rs2 logs one more
# "Finished recovering queue" line (RecoveredReplicationSource.tryFinish: the endpoint of the finished source is never stopped = the leak); then restart rs1 with the boot settings
# (/work/run/rs1.env: nofile limit, JDK, JAVA_TOOL_OPTIONS; no EMFILE notes) and wait until it serves again and has opened its WAL. Exit 0 = the queue was recovered and rs1 is back;
# 3 = no "Finished recovering queue" within the wait (rs1 is restarted anyway); 4 = rs1 did not come back; 2 = setup broken.
set -u
. /work/run/rs1.env || exit 2
unset EMFILE_NOTE_FILE
export JAVA_HOME JAVA_TOOL_OPTIONS HBASE_HOME="$HB"
L="$(ls /logs/hbase-meltrs2-regionserver-*.log 2>/dev/null | head -1)"
[ -n "$L" ] || { echo "no rs2 log"; exit 2; }
rs1pid() { ps -eo pid,args | awk '/hbase.id.str=meltrs1 / && /HRegionServer/ && /java/ && !/awk/ {print $1}' | head -1; }
# rs1 is back when it serves again and has opened its WAL (the WAL is then in rs1's queue of peer 1, which rs2 recovers at the next trigger).
R1L=/logs/hbase-meltrs1-regionserver-$(hostname).log
rs1wal() { grep -c 'New WAL /work/dataA/hbase/WALs/localhost,16020,' "$R1L" 2>/dev/null || echo 0; }
start_rs1() {
  local S0; S0=$(rs1wal)
  ( ulimit -n "$FD_LIMIT"; export HBASE_CONF_DIR=/work/confA HBASE_IDENT_STRING=meltrs1; setsid "$HB/bin/hbase-daemon.sh" start regionserver ) > /dev/null 2>&1
  for k in $(seq 1 150); do
    (exec 3<>/dev/tcp/127.0.0.1/16030) 2>/dev/null && [ -n "$(rs1pid)" ] && [ "$(rs1wal)" -gt "$S0" ] && return 0
    sleep 1
  done
  return 1
}
BEFORE=$(grep -c 'Finished recovering queue' "$L")
P1=$(rs1pid)
if [ -z "$P1" ]; then echo "rs1 not running before the trigger: restart only"; start_rs1; exit 2; fi
# start code of the running rs1: when its queue of peer 1 is empty at the stop (rs1's own source already removed its closed, fully read WAL: a race seen in about 1 of 11
# cycles), rs2 logs "Removed empty localhost,16020,<start code>/1" and no RecoveredReplicationSource starts: stop waiting then (exit 3).
SC=$(grep -o 'Serving as localhost,16020,[0-9]*' "$R1L" | tail -1 | cut -d, -f3)
kill -TERM "$P1"
for k in $(seq 1 120); do [ -d "/proc/$P1" ] || break; sleep 1; done
[ -d "/proc/$P1" ] && echo "rs1 $P1 still alive after 120 s"
N=$BEFORE
for k in $(seq 1 180); do
  N=$(grep -c 'Finished recovering queue' "$L")
  [ "$N" -gt "$BEFORE" ] && break
  [ -n "$SC" ] && grep -q "Removed empty localhost,16020,$SC/1" "$L" && { echo "queue of rs1 ($SC) was empty: no recovered source"; break; }
  sleep 1
done
start_rs1 || { echo "rs1 did not come back"; exit 4; }
# 7.5 s, not 5 s (2026-12-31, measured with DEBUG on the reader, MELT_socket/logs/diag_1231/phase78.py): rs1's replication WAL reader polls at reader start + 0, 2, 5, 9 s (the wait grows by 1 s per empty poll); with
# 5 s the next trigger stopped rs1 about 0.3 s after the +5 s poll, and a stop within ~5 ms of it let the reader drop the closed WAL from the queue (rs2 "Removed empty", exit 3).
# With 7.5 s the stop falls about 7.8 s after the reader start, more than 1 s from the polls at +5 and +9 s.
sleep 7.5
echo "finished_before=$BEFORE after=$N wait_s=$k"
# the line the integrity check compares (2026-12-31, docs/S29): queues rs2 finished during this trigger (1 expected); the counts above are cumulative and wait_s is timing
echo "recovered=$((N - BEFORE))"
[ "$N" -gt "$BEFORE" ] || exit 3
exit 0
