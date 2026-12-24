#!/bin/bash
# 34_SirixDB prepare (inside the container, after the health check, before any trigger): create database mydb / resource products (PUT /mydb/products with a small JSON document), then wait until
# the JVM start-up is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at every collection, so triggers sent in the start-up GC phase leave no growth.
set -u
CODE=$(curl -s -o /work/tmp/put.out -w '%{http_code}' -m 30 -X PUT -H "Content-Type: application/json" -d '{"items":[]}' http://127.0.0.1:9443/mydb/products)
[ "$CODE" = 200 ] || { echo "prepare: PUT /mydb/products failed (HTTP $CODE): $(head -c 200 /work/tmp/put.out)" >&2; exit 1; }
J="${JDK_HOME:-/usr/lib/jvm/java-25-openjdk-amd64}/bin/jstat"
[ -x "$J" ] || J=/usr/lib/jvm/java-25-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/sirix-rest-api/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no sirix process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: database created, gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
