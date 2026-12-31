#!/bin/bash
# 55_Hadoop_10 (HADOOP-7146), inside the container: trigger.sh ; one trigger = one JobTracker restart = one TaskTracker reinit = one stopped (leaked) IPC server.
# 1. stop the JobTracker (SIGTERM, SIGKILL after 10 s) and start a new one (jt.sh, fd limit of the leg, pristine tree);
# 2. the running TaskTracker heartbeats to the new JobTracker, which does not know it and answers ReinitTrackerAction; the TaskTracker logs
#    "Reinitializing local state", runs close() (taskReportServer.stop(): read + write selector leak) and initialize() (new RPC server);
# 3. wait until the new JobTracker logs "Adding tracker tracker_" (the reinitialized TaskTracker registered again: the next restart gets a reinit again).
# exit 0 when both lines are seen, exit 1 when that takes more than 100 s. The fixed class (upstream fix) changes nothing in this sequence, so the trigger stays ok with the fix.
set -u
TTLOG="$(cat /work/run/tt_log_path)"
S0=$(stat -c %s "$TTLOG" 2>/dev/null || echo 0)
bash /scenario/jt.sh stop || exit 1
bash /scenario/jt.sh start || exit 1
JTLOG="$(cat /work/run/jt_log_path)"
re=0; reg=0
for i in $(seq 1 500); do
  sleep 0.2
  if [ "$re" = 0 ]; then
    S=$(stat -c %s "$TTLOG" 2>/dev/null || echo 0); [ "$S" -lt "$S0" ] && S0=0          # daily log roll-over: read the new file from the start
    tail -c +$((S0 + 1)) "$TTLOG" 2>/dev/null | grep -q 'Reinitializing local state' && re=1
  fi
  [ "$reg" = 0 ] && grep -q 'Adding tracker tracker_' "$JTLOG" 2>/dev/null && reg=1
  [ "$re" = 1 ] && [ "$reg" = 1 ] && exit 0
done
echo "trigger: reinit=$re registered=$reg after 100 s" >&2
exit 1
