#!/bin/bash
# 5_Hadoop_2 (HDFS-13039), inside the container: trigger.sh ; one trigger = K more failed reconstruction source reads on DataNode 4.
# The leak is driven by the NameNode (no client call reaches it): prepare.sh set the fault once, the NameNode sends the reconstruction of every faulted block group to
# DataNode 4 (about 2 per second) and again after the shipped pending timeout (300 s); every failed read of DataNode 2 leaks one connected peer. The trigger waits until
# K more "Exception while creating remote block reader" lines are in this boot's DataNode 4 log (= K leak events), exit 0; exit 1 when that takes more than 400 s
# (longer than one pending timeout: condition gone, e.g. the DataNode 2 DirectoryScanner reconciled the faulted replicas, or DataNode 4 hung). The fixed class (upstream
# fix) logs the same line before it closes the peer, so the trigger stays ok with the fix and the count of ok triggers is comparable.
set -u
K=10
LOG=/logs/dn4.log
S0=$(stat -c %s "$LOG")
n=0
for i in $(seq 1 2000); do
  sleep 0.2
  n=$(tail -c +$((S0 + 1)) "$LOG" | grep -c 'Exception while creating remote block reader')
  [ "$n" -ge "$K" ] && exit 0
done
echo "trigger: only $n of $K failed reconstruction reads in 400 s" >&2
exit 1
