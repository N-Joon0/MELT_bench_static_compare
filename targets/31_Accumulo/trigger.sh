#!/bin/bash
# 31_Accumulo (ACCUMULO-4317), inside the container: trigger.sh ; one trigger = one status round of the Master's Status Thread (about 10 s while tablet servers are bad).
# The leak is periodic (no client call reaches it): in every round Master.gatherTableInformation asks each registered tsK.local tablet server for its status and each call
# fails in TTimeoutTransport.create with UnknownHostException (one leaked SocketChannel each; plus one failed halt per tsK every 4th round, and the Metadata Tablets
# watcher's assignment retries when they run, about 1 per s). The round ends with the DEBUG line "Finished gathering information from N servers" in the Master's debug log.
# The trigger waits for the next such line in this boot's Master debug log, then checks that the round had failed transports to tsK ("Failed to open transport to
# tsK.local", logged by ThriftUtil after the failed create), exit 0; exit 1 when no round ends within 30 s (Master hung) or the round had no tsK failure (condition gone).
# ThriftUtil logs the same line with the upstream fix (it only adds the close in TTimeoutTransport), so the trigger stays ok with the fix and ok counts are comparable.
set -u
H=$(hostname)
DL="/logs/master_$H.debug.log"
ML="/logs/master_$H.log"
D0=$(stat -c %s "$DL")
M0=$(stat -c %s "$ML")
for i in $(seq 1 150); do
  sleep 0.2
  if tail -c +$((D0 + 1)) "$DL" | grep -q 'Finished gathering information from'; then
    n=$(tail -c +$((M0 + 1)) "$ML" | grep -Ec 'Failed to open transport to ts[0-9]+\.local')
    [ "$n" -ge 1 ] && exit 0
    echo "trigger: status round without a failed transport to tsK" >&2
    exit 1
  fi
done
echo "trigger: no status round ended within 30 s" >&2
exit 1
