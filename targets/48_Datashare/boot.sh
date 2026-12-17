#!/bin/bash
# 48_Datashare boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# ICIJ Datashare 21.15.4 (jar datashare-dist-21.15.4-all.jar) on JDK 21, ICIJ/extract#69: EmbeddedDocumentExtractor.extract (extract 9.15.3) opens the root file of an embedded document with
# new FileInputStream and never closes it, so every request for an embedded document whose artifact cache entry is empty leaves fds on the root zip and the artifact raw file.
# Second system: Elasticsearch 8.19.8 (scenarios/48_Datashare/fetch.sh), single node, security off, 127.0.0.1:9200, run as uid 1000 (ES refuses root), heap -Xms1g -Xmx1g, same fd limit as the
# target. Corpus: 600 zip files with 3 text entries each in /work/data (driver/make_corpus.py), indexed once by the Datashare CLI (--mode CLI --stages SCAN,INDEX; the ES data in /work/es is kept
# between boots and re-indexed only when the document count is not the expected 2400). The artifact cache /work/artifacts is wiped at every boot. Datashare server: --mode LOCAL, memory queues,
# in-memory SQLite, port 8080, shipped JVM ergonomics (no -Xmx). BASELINE ONLY for now: aj / rm legs are added when the MELT side is built.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8080
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-21-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
ES=/work/elasticsearch-8.19.8
JAR=/work/datashare-dist-21.15.4-all.jar
NROOT=600
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
[ -d "$ES" ] || { echo "BOOT_FAILED: $ES missing (run scenarios/48_Datashare/fetch.sh)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/(datashare-dist|org.elasticsearch.bootstrap)/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/(datashare-dist|org.elasticsearch.bootstrap)/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp /work/artifacts
mkdir -p /work/run/es_conf /work/es/data /work/es/logs /work/tmp /work/artifacts /work/home "$LOG_DIR"
cp -r "$ES/config/." /work/run/es_conf/
cat > /work/run/es_conf/elasticsearch.yml <<EOC
cluster.name: datashare
node.name: n1
path.data: /work/es/data
path.logs: /work/es/logs
network.host: 127.0.0.1
http.port: 9200
discovery.type: single-node
xpack.security.enabled: false
xpack.ml.enabled: false
EOC
python3 /scenario/driver/make_corpus.py /work/data $NROOT
chown -R 1000:1000 /work/run/es_conf /work/es /work/tmp "$ES"
TS="$(date +%s)"
# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (Elasticsearch dies at start: failed to create a child event loop, Too many open files); results/boot_noapc_2026-12-08/48_Datashare_base.json.
( cd "$ES" && ulimit -n "$FD_LIMIT" && export ES_PATH_CONF=/work/run/es_conf ES_JAVA_OPTS="-Xms1g -Xmx1g -Djava.io.tmpdir=/work/tmp -XX:ActiveProcessorCount=4" && exec setsid setpriv --reuid=1000 --regid=1000 --clear-groups bin/elasticsearch ) < /dev/null >> "$LOG_DIR/es_${TS}.log" 2>&1 &
ES_OK="no"
for i in $(seq 1 180); do
  if curl -s -m 3 "http://127.0.0.1:9200/_cluster/health?wait_for_status=yellow&timeout=2s" 2>/dev/null | grep -q '"status"'; then ES_OK="yes"; break; fi
  sleep 1
done
[ "$ES_OK" = "yes" ] || { echo "BOOT_FAILED: elasticsearch did not start" >&2; tail -15 "$LOG_DIR/es_${TS}.log" >&2; exit 1; }
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp -Duser.home=/work/home"
DSARGS=(--elasticsearchAddress http://127.0.0.1:9200 --queueType MEMORY --busType MEMORY --dataSourceUrl 'jdbc:sqlite:file:memorydb.db?mode=memory&cache=shared' --artifactDir /work/artifacts)
CNT=$(curl -s -m 10 "http://127.0.0.1:9200/local-datashare/_count?q=type:Document" 2>/dev/null | sed 's/.*"count":\([0-9]*\).*/\1/')
case "$CNT" in ''|*[!0-9]*) CNT=0;; esac
# static_compare: the Datashare indexer sometimes drops a child document without any error (seen: 2398 of 2400, a race between the root and child writers). Index again (on top of the first result), at most 3 times in total.
for ATTEMPT in 1 2 3; do
  [ "$CNT" -eq $((NROOT * 4)) ] && break
  [ "$ATTEMPT" -eq 1 ] && curl -s -m 30 -X DELETE "http://127.0.0.1:9200/local-datashare" > /dev/null 2>&1   # later attempts index again on top of the same index (documents are keyed by path hash, so a missing child is added)
  ( cd /work && "$JAVA_HOME/bin/java" -jar "$JAR" --mode CLI --stages SCAN,INDEX --dataDir /work/data "${DSARGS[@]}" ) > "$LOG_DIR/index_${TS}_try${ATTEMPT}.log" 2>&1
  curl -s -m 30 -X POST "http://127.0.0.1:9200/local-datashare/_refresh" > /dev/null 2>&1
  CNT=$(curl -s -m 10 "http://127.0.0.1:9200/local-datashare/_count?q=type:Document" 2>/dev/null | sed 's/.*"count":\([0-9]*\).*/\1/')
  case "$CNT" in ''|*[!0-9]*) CNT=0;; esac
  echo "index attempt $ATTEMPT: $CNT documents" >&2
done
[ "$CNT" -eq $((NROOT * 4)) ] || { echo "BOOT_FAILED: index holds $CNT documents, expected $((NROOT * 4))" >&2; tail -15 "$LOG_DIR/index_${TS}_try3.log" >&2; exit 1; }
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( cd /work && ulimit -n "$FD_LIMIT" && exec setsid "$JAVA_HOME/bin/java" -jar "$JAR" --mode LOCAL --tcpListenPort $PORT --dataDir /work/data "${DSARGS[@]}" ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 180); do
  if (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/datashare-dist/ && /java/ && /LOCAL/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -12 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
