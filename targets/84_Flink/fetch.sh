#!/bin/bash
# Runs after sc.py fetch has extracted flink-1.10.1 (FLINK-13689) into /pristine and its source into /src. Port of the MELT_bench fetch.sh: builds the user job of the survey (job/src/EsJob.java: one
# operator whose Elasticsearch 6 sink is opened against 127.0.0.1:9200, where nothing listens) as /pristine/job/esjob.jar = job classes + classes of the shaded connector
# flink-sql-connector-elasticsearch6_2.11-1.10.1 (Maven Central, sha1). The leak classes are in that jar, so the recipe names job/ as the swap directory; boot.sh submits this jar.
# SC only, source step (adapt_source.py): the shaded connector has Elasticsearch and HttpClient under org.apache.flink.elasticsearch6.shaded, so the three leak files in /src get the same package
# names, and three casts that the newer Elasticsearch 6 API needs. fix.patch is made against this source.
set -eu
P=/pristine
CONN="$(python3 -I /sc/fetch_extra.py https://repo1.maven.org/maven2/org/apache/flink/flink-sql-connector-elasticsearch6_2.11/1.10.1/flink-sql-connector-elasticsearch6_2.11-1.10.1.jar sha1 45fb90dee29f3abe9cae1c60a74cca6d83b841e9)"
mkdir -p "$P/job"
if [ ! -f "$P/job/esjob.jar" ]; then
  W="$(mktemp -d /tmp/sc_84_XXXXXX)"; mkdir -p "$W/fat" "$W/classes"
  "$JAVA_HOME/bin/javac" -nowarn -cp "$P/flink-1.10.1/lib/flink-dist_2.11-1.10.1.jar:$CONN" -d "$W/classes" /scenario/job/src/EsJob.java
  (cd "$W/fat" && "$JAVA_HOME/bin/jar" xf "$CONN")
  rm -rf "$W/fat/META-INF"/*.SF "$W/fat/META-INF"/*.RSA "$W/fat/META-INF"/*.DSA "$W/fat/META-INF/MANIFEST.MF"
  cp -r "$W/classes/." "$W/fat/"
  (cd "$W/fat" && "$JAVA_HOME/bin/jar" cf "$P/job/esjob.jar" .)
fi
ls -la "$P/job/esjob.jar"
python3 -I /scenario/adapt_source.py "$(python3 -c 'import json;print(json.load(open("/src/.sc_src.json"))["root"])')"
echo "fetch.sh done"
