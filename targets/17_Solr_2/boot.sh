#!/bin/bash
# 17_Solr_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Solr 1.4.1 example with the shipped DIH multi-core home (example-DIH/solr, core "mail"): DataImportHandler PlainTextEntityProcessor.nextRow never closes its reader (SOLR-1598), one fd on
# the imported text file per import. The shipped mail data-config.xml needs an IMAP account, so scenarios/17_Solr_2/data-config.xml (FileDataSource + PlainTextEntityProcessor over /work/in/<file>)
# replaces it at every boot; /work/in gets one small text file f0.txt and the 20 files g1..g20.txt that one import reads (FileListEntityProcessor with a nested PlainTextEntityProcessor, multi-fd trigger 2026-12-22: 20 fds per import). BASELINE ONLY for now: aj / rm legs are added when the MELT side is built. Shipped JVM heap (no flags).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8983
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-solr-1.4.1
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/start.jar/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/start.jar/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

cd "/work/$DIST/example" || exit 1
rm -rf example-DIH/solr/mail/data work /work/tmp /work/in
mkdir -p /work/tmp /work/in "$LOG_DIR"
[ -f example-DIH/solr/mail/conf/data-config.xml.orig ] || cp example-DIH/solr/mail/conf/data-config.xml example-DIH/solr/mail/conf/data-config.xml.orig
cp /scenario/data-config.xml example-DIH/solr/mail/conf/data-config.xml
printf 'plain text for the dataimport\nsecond line\n' > /work/in/f0.txt
for k in $(seq 1 20); do printf 'plain text for the dataimport\nsecond line\n' > /work/in/g$k.txt; done
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT" && exec setsid "$JAVA_HOME/bin/java" -Djava.io.tmpdir=/work/tmp -Dsolr.solr.home=example-DIH/solr -jar start.jar ) < /dev/null >> "$BOOT_LOG" 2>&1 &
SERVER_PID=$!
BOOT_OK="no"
for i in $(seq 1 120); do
  if [ "$(curl -s -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/solr/mail/admin/ping")" = "200" ]; then BOOT_OK="yes"; break; fi
  kill -0 "$SERVER_PID" 2>/dev/null || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" >&2; kill -9 "$SERVER_PID" 2>/dev/null; exit 1; fi
sleep 2
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
