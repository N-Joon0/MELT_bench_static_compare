#!/bin/bash
# Runs after sc.py fetch has extracted apache-hive-3.1.2-bin (HIVE-24569). The Hive tarball has no launcher for the LLAP daemon and no Tez / Hadoop jars: the survey ran
# `java -cp conf:hive lib/*:<Tez 0.9.1 jars>:<Hadoop 3.1.0 jars> LlapDaemon`. The jars of those two second systems are copied into <dist>/ext/tez and <dist>/ext/hadoop (checksummed
# downloads, same list as the survey), so that the dist directory alone holds the whole class path and build_melt.py sees it.
set -eu
S=/scenario
D="/pristine/apache-hive-3.1.2-bin"
[ -d "$D/lib" ] || { echo "fetch.sh: $D missing (run sc.py fetch first)" >&2; exit 1; }
if [ -d "$D/ext/tez" ] && [ -d "$D/ext/hadoop" ]; then echo "ext already present"; else
  TZ="$(python3 -I /sc/fetch_extra.py https://archive.apache.org/dist/tez/0.9.1/apache-tez-0.9.1-bin.tar.gz sha512 93c308b61b707b946ed3fc07d124f067135ce17b961866d92f683af565db9bb6915abaf3b778aaa656dfc20d18f644a59dbfabed951577bf5840d07b557a3ac1)"
  HD="$(python3 -I /sc/fetch_extra.py https://archive.apache.org/dist/hadoop/common/hadoop-3.1.0/hadoop-3.1.0.tar.gz sha256 670d2ced595fa42d9fa1a93c4e39b39f47002cad1553d9df163ee828ca5143e7)"
  W=/cache/fetch_work_hive; mkdir -p "$W" "$D/ext/tez" "$D/ext/hadoop"
  tar -xzf "$TZ" -C "$W"
  tar -xzf "$HD" -C "$W" --wildcards 'hadoop-3.1.0/share/hadoop/common/*' 'hadoop-3.1.0/share/hadoop/yarn/*' 'hadoop-3.1.0/share/hadoop/mapreduce/*' 'hadoop-3.1.0/share/hadoop/hdfs/*'
  T="$W/apache-tez-0.9.1-bin"
  for j in tez-api-0.9.1 tez-common-0.9.1 tez-runtime-internals-0.9.1 tez-runtime-library-0.9.1 tez-mapreduce-0.9.1 tez-dag-0.9.1 hadoop-shim-0.9.1 hadoop-shim-2.7-0.9.1; do cp "$T/$j.jar" "$D/ext/tez/"; done
  for j in RoaringBitmap-0.4.9 commons-collections4-4.1 async-http-client-1.8.16 metrics-core-3.1.0; do cp "$T/lib/$j.jar" "$D/ext/tez/"; done
  H="$W/hadoop-3.1.0/share/hadoop"
  # the survey's order was common/*, common/lib/*, yarn/*, mapreduce/*, hdfs/*: a jar name that exists already is not copied again
  for d in common common/lib yarn mapreduce hdfs; do for f in "$H/$d"/*.jar; do [ -e "$D/ext/hadoop/$(basename "$f")" ] || cp "$f" "$D/ext/hadoop/"; done; done
  echo "ext/tez: $(ls "$D/ext/tez" | wc -l) jars, ext/hadoop: $(ls "$D/ext/hadoop" | wc -l) jars"
fi
# the conf of the survey: llap-daemon-site.xml written by hand, llap-daemon-log4j2.properties taken unchanged from hive-llap-server-3.1.2.jar
mkdir -p "$D/llapconf"
cp "$S/conf/llap-daemon-site.xml" "$D/llapconf/"
( cd "$D/llapconf" && unzip -o -q "$D/lib/hive-llap-server-3.1.2.jar" llap-daemon-log4j2.properties )
test -f "$D/llapconf/llap-daemon-log4j2.properties"
echo "fetch.sh done"
