#!/bin/bash
# 30_Flume_3 (FLUME-2905), inside the container: trigger.sh ; one trigger = one LifecycleSupervisor retry round of the condition prepare.sh created.
# The leak is periodic (no client call reaches it): the NT busy-port netcat sources fail start() every 3 s, one leaked ServerSocketChannel per failure.
# The trigger waits until NT more "Unable to bind to socket" lines are in this boot's flume log (= NT failed starts = NT leak events, about 3 s), exit 0;
# exit 1 when that takes more than 15 s (condition gone, agent hung). The fixed class (upstream fix) logs the same line before it closes the channel, so the
# trigger stays ok with the fix and the count of ok triggers is comparable.
set -u
FLOG=$(cat /work/run/flume_log_path)
NT=$(cat /work/run/nt 2>/dev/null || echo 1)
S0=$(stat -c %s "$FLOG")
for i in $(seq 1 75); do
  sleep 0.2
  n=$(tail -c +$((S0 + 1)) "$FLOG" | grep -c 'Unable to bind to socket')
  [ "$n" -ge "$NT" ] && exit 0
done
echo "trigger: only $n of $NT bind failures in 15 s" >&2
exit 1
