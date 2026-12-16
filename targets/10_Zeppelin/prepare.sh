#!/bin/bash
# 10_Zeppelin prepare (inside the container, after the health check, before any trigger): create the note n1 with one paragraph `%spark println(sc.version)` through the REST API and store the note
# and paragraph ids in /work/run (note_id, para_id; the trigger reads them), then wait until the JVM start-up is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at
# every collection, so triggers sent in the start-up GC phase leave no growth.
set -u
B=http://127.0.0.1:8080/api
R=$(curl -s -m 30 -X POST -H "Content-Type: application/json" -d '{"name":"n1","paragraphs":[{"title":"p","text":"%spark\nprintln(sc.version)"}]}' $B/notebook)
NID=$(python3 -I -c 'import json,sys; print(json.loads(sys.argv[1])["body"])' "$R" 2>/dev/null)
[ -n "$NID" ] || { echo "prepare: note not created: $(echo "$R" | head -c 300)" >&2; exit 1; }
PID=$(curl -s -m 30 $B/notebook/$NID | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["body"]["paragraphs"][0]["id"])' 2>/dev/null)
[ -n "$PID" ] || { echo "prepare: paragraph id not found" >&2; exit 1; }
mkdir -p /work/run
echo "$NID" > /work/run/note_id
echo "$PID" > /work/run/para_id
J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/org.apache.zeppelin.server.ZeppelinServer/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no zeppelin process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: note $NID paragraph $PID, gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
