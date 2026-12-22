#!/bin/bash
# 27_IoTDB trigger: one leader change of the ConfigNode group. Freeze the current leader JVM (SIGSTOP) until another ConfigNode is leader and has finished
# its leader start-up, then SIGCONT. Leader detection = the ConfigNode RPC showConfigNodes (the call behind `show confignodes`, driver/scn.sh):
# only the leader answers SUCCESS; the new leader counts as started when the remaining follower is Running in its list (its heartbeat service starts after
# ProcedureManager.shiftExecutor(true), where IOTDB-5118 leaks the Files.list streams). No use of the leaked directory fds. Serialised with flock.
set -u
exec 9>/work/trig.lock
flock 9
PORTS="22277 22287 22297"
pid_of() { for p in $(ps -eo pid,args | awk '/org.apache.iotdb.confignode.service.ConfigNode/ && /[j]ava/ && !/awk/ {print $1}'); do
  [ "$(readlink /proc/$p/cwd)" = "/work/cn$(( ($1 - 22277) / 10 + 1 ))" ] && { echo $p; return; }; done; }
cur=$(bash /scenario/driver/scn.sh 30 - 0 $PORTS) || { echo "no leader answers showConfigNodes: $cur"; exit 1; }
old=$(echo "$cur" | awk '/^LEADER/ {print $2}')
leader=$(pid_of $old)
[ -n "$leader" ] || { echo "no ConfigNode JVM for leader port $old"; exit 1; }
kill -STOP $leader
new=$(bash /scenario/driver/scn.sh 60 $old 1 $PORTS); rc=$?
kill -CONT $leader
sleep 3
if [ $rc = 0 ]; then nl=$(echo "$new" | awk '/^LEADER/ {print $2}'); echo "$(pid_of $nl)" > /work/leader.pid; echo "election done old=$leader ($old) new=$(pid_of $nl) ($nl)"; exit 0; fi
echo "no new leader within 60 s: $new"; exit 1
