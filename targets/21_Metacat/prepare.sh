#!/bin/bash
# 21_Metacat prepare (inside the container, after the health check, before any trigger): upload the 27019 byte data object test.1.1 with the legacy API (login + action=upload; an already existing
# docid is kept), check that DataONE getObject returns it, then wait until the JVM start-up is over (young GC count stable for 15 s): the Cleaner closes the leaked fds at every collection.
set -u
ADMIN="uid=admin,o=melt,dc=ecoinformatics,dc=org"
C=/work/tmp/prep_cj.txt
rm -f $C
python3 -c "import os,sys; sys.stdout.buffer.write(os.urandom(27019))" > /work/tmp/obj.bin
curl -s -m 30 -c $C --data-urlencode action=login --data-urlencode qformat=xml --data-urlencode "username=$ADMIN" --data-urlencode password=admin123 http://127.0.0.1:8080/metacat/metacat | grep -q "Authentication successful" || { echo "prepare: legacy login failed" >&2; exit 1; }
curl -s -m 60 -b $C -F action=upload -F docid=test.1.1 -F datafile=@/work/tmp/obj.bin http://127.0.0.1:8080/metacat/metacat > /work/tmp/upload.out 2>&1
[ "$(curl -s -m 30 -b $C -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/metacat/d1/mn/v2/object/test.1.1)" = "200" ] || { echo "prepare: getObject test.1.1 did not answer 200 ($(head -c 200 /work/tmp/upload.out))" >&2; exit 1; }
J=${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}/bin/jstat
[ -x "$J" ] || J=/usr/lib/jvm/java-11-openjdk-amd64/bin/jstat
P=$(ps -eo pid,args | awk '/org.apache.catalina.startup.Bootstrap/ && /java/ && !/awk/ && !/prepare.sh/ {print $1}' | head -1)
[ -n "$P" ] || { echo "prepare: no tomcat process" >&2; exit 1; }
last=""; stable=0
for i in $(seq 1 180); do
  c=$($J -gc "$P" | awk 'NR==2 {print $13 "/" $15}')
  if [ "$c" = "$last" ]; then stable=$((stable+1)); else stable=0; last="$c"; fi
  [ "$stable" -ge 15 ] && { echo "prepare done: test.1.1 present, gc counts stable at $c after $i s"; exit 0; }
  sleep 1
done
echo "prepare: gc counts still changing after 180 s ($last)" >&2
exit 1
