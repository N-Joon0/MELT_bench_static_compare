#!/bin/bash
# 41_ZooKeeper (ZOOKEEPER-2442), inside the container: trigger.sh ; one trigger = one leader-election round of the LOOKING peer.
# The leak is periodic (no client call reaches it): the condition is in the peer's own config (boot.sh: NP voting peers with unresolvable names), and every
# election round calls QuorumCnxManager.connectOne once per such peer; each failed attempt logs "Cannot open channel to <sid> at election address" and leaks the socket.
# The round period is the shipped back-off (200 ms doubling up to 60 s, then every 60 s). The trigger waits until NP more such lines are in this boot's log
# (= NP leak events = one round), exit 0; exit 1 when the peer process is gone or when that takes more than 90 s (condition gone, peer hung).
# The fixed class (upstream fix) logs the same line before it closes the socket, so the trigger stays ok with the fix and the count of ok triggers is comparable.
set -u
PAT='org.apache.zookeeper.server.quorum.QuorumPeerMain'
alive() { [ -n "$(ps -eo pid,args | awk -v p="$PAT" 'index($0, p) && /java/ && !/awk/ {print $1}')" ]; }
ZLOG=$(cat /work/run/zk_log_path)
NP=$(cat /work/run/np 2>/dev/null || echo 60)
alive || { echo "trigger: zookeeper peer not running" >&2; exit 1; }
S0=$(stat -c %s "$ZLOG")
n=0
for i in $(seq 1 450); do
  sleep 0.2
  n=$(tail -c +$((S0 + 1)) "$ZLOG" | grep -c 'Cannot open channel to')
  [ "$n" -ge "$NP" ] && exit 0
  [ $((i % 25)) -eq 0 ] && { alive || { echo "trigger: zookeeper peer gone during the round ($n of $NP)" >&2; exit 1; }; }
done
echo "trigger: only $n of $NP failed connects in 90 s" >&2
exit 1
