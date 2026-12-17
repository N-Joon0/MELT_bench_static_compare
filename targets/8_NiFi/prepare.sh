#!/bin/bash
# 8_NiFi prepare (once after the health check, inside the container): create the TailFile processor of the survey through the REST API of NiFi 0.4.1 and leave it STOPPED (the trigger starts and
# stops it): File to Tail /work/tl/app.log, Rolling Filename Pattern app.log.*, State File /work/state/tail.state, Initial Start Position Beginning of File, run schedule 1 sec, success auto-terminated.
# The processor id and the client id go to /work/run (read by driver/tail_cycle.py). Then wait until the JVM start-up is over (young GC count stable for 15 s) so that the fd count is steady.
set -u
B=http://127.0.0.1:8080/nifi-api/controller
mkdir -p /work/run /work/tl /work/state
CID=$(curl -s "$B" | sed 's/.*"clientId":"\([^"]*\)".*/\1/')
V=0
J() { curl -s -H "Content-Type: application/json" "$@"; }
nextv() { grep -o '"revision":{[^}]*}' | grep -o '"version":[0-9]*' | cut -d: -f2; }
R=$(curl -s -X POST "$B/process-groups/root/processors" --data-urlencode "name=tail" --data-urlencode "type=org.apache.nifi.processors.standard.TailFile" --data-urlencode "x=100" --data-urlencode "y=100" \
    --data-urlencode "clientId=$CID" --data-urlencode "version=$V")
TF=$(echo "$R" | sed 's/.*"processor":{"id":"\([^"]*\)".*/\1/'); V=$(echo "$R" | nextv)
[ "${#TF}" -eq 36 ] && [ -n "$V" ] || { echo "prepare: TailFile not created: $(echo "$R" | head -c 300)" >&2; exit 1; }
R=$(J -X PUT "$B/process-groups/root/processors/$TF" -d "{\"revision\":{\"clientId\":\"$CID\",\"version\":$V},\"processor\":{\"id\":\"$TF\",\"config\":{\"properties\":{\"File to Tail\":\"/work/tl/app.log\",\"Rolling Filename Pattern\":\"app.log.*\",\"State File\":\"/work/state/tail.state\",\"Initial Start Position\":\"Beginning of File\"},\"schedulingPeriod\":\"1 sec\",\"autoTerminatedRelationships\":[\"success\"]}}}")
V=$(echo "$R" | nextv); [ -n "$V" ] || { echo "prepare: TailFile config failed: $(echo "$R" | head -c 400)" >&2; exit 1; }
echo "$R" | grep -q '"Rolling Filename Pattern":"app.log.\*"' || { echo "prepare: properties not applied: $(echo "$R" | head -c 600)" >&2; exit 1; }
echo "$TF" > /work/run/proc.id
echo "$CID" > /work/run/client.id
J="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}/bin/jstat"
[ -x "$J" ] || J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/org.apache.nifi.NiFi/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no nifi process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: TailFile $TF stopped, gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
