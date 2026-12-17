#!/bin/bash
# 73_NiFi_3 prepare (once after the health check, inside the container): create an EncryptContent processor through the REST API and give it a PGP public key ring, so that every validation
# of the processor (GET of the processor, NIFI-888) opens /work/keys/pubring.gpg and leaves it open. The processor id is written to /work/run/proc_id (the trigger reads it).
# Then wait until the JVM start-up is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at every collection, so triggers sent during the start-up GC phase leave no growth.
set -u
B=http://127.0.0.1:8080/nifi-api/controller
mkdir -p /work/run
CID=$(curl -s "$B" | sed 's/.*"clientId":"\([^"]*\)".*/\1/')
R=$(curl -s -X POST "$B/process-groups/root/processors" \
  --data-urlencode "name=enc" --data-urlencode "type=org.apache.nifi.processors.standard.EncryptContent" \
  --data-urlencode "x=100" --data-urlencode "y=100" --data-urlencode "clientId=$CID" --data-urlencode "version=0")
ID=$(echo "$R" | sed 's/.*"processor":{"id":"\([^"]*\)".*/\1/')
VER=$(echo "$R" | sed 's/.*"version":\([0-9]*\).*/\1/')
[ -n "$ID" ] && [ "${#ID}" -eq 36 ] || { echo "prepare: processor not created: $R" | head -c 400 >&2; exit 1; }
BODY="{\"revision\":{\"clientId\":\"$CID\",\"version\":$VER},\"processor\":{\"id\":\"$ID\",\"config\":{\"properties\":{\"Mode\":\"Encrypt\",\"Encryption Algorithm\":\"PGP\",\"public-keyring-file\":\"/work/keys/pubring.gpg\",\"public-key-user-id\":\"tester\"}}}}"
CODE=$(curl -s -o /work/run/put.out -w '%{http_code}' -X PUT -H "Content-Type: application/json" "$B/process-groups/root/processors/$ID" -d "$BODY")
[ "$CODE" = 200 ] && grep -q '"public-keyring-file":"/work/keys/pubring.gpg"' /work/run/put.out || { echo "prepare: configuring the processor failed (HTTP $CODE): $(head -c 300 /work/run/put.out)" >&2; exit 1; }
echo "$ID" > /work/run/proc_id
J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/org.apache.nifi.NiFi/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no nifi process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: processor $ID, gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
