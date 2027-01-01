#!/bin/bash
# Runs after sc.py fetch has extracted apache-storm-1.2.4 (STORM-2732). Port of the MELT_bench fetch.sh: same archives (checksummed through /sc/fetch_extra.py), same recipe, paths under /pristine.
# Second systems of the survey: Hadoop 2.6.5 (HDFS NameNode + DataNode; the client jars also go into the topology jar) and the Maven Central jars storm-hdfs-1.2.4 and
# storm-autocreds-1.2.4 (the binary distribution has no storm-hdfs jar). Builds the user topology (topo/src/HdfsTopo.java) as /pristine/topo/hdfstopo.jar = topology classes + storm-hdfs +
# storm-autocreds + the Hadoop 2.6.5 client jars. The leak class AbstractHdfsBolt is in that jar, so the recipe names topo/ as the swap directory; boot.sh submits this jar at every boot.
set -eu
B=/pristine
JDK="${JAVA_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
x() { python3 -I /sc/fetch_extra.py "$@"; }
if [ ! -d "$B/hadoop-2.6.5/bin" ]; then
  tar -xzf "$(x https://archive.apache.org/dist/hadoop/common/hadoop-2.6.5/hadoop-2.6.5.tar.gz sha512 fd9d24155bb18475c25bc6a88284a696224d5ef38503c5c3f1d4c0b65ae1c552d90d2136ca0fa45294d62204eed3d1154785c12cc260cca42ea2fbf027b461b2)" -C "$B" --exclude='hadoop-2.6.5/share/doc'
fi
mkdir -p "$B/dl" "$B/topo" "$B/trig"
SH="$(x https://repo1.maven.org/maven2/org/apache/storm/storm-hdfs/1.2.4/storm-hdfs-1.2.4.jar sha1 b22036374c29ca647bfdbde5b695713fb3fe7c55)"
SA="$(x https://repo1.maven.org/maven2/org/apache/storm/storm-autocreds/1.2.4/storm-autocreds-1.2.4.jar sha1 b2df51d37daed2c815ee356acb8f92318afea2a4)"
cp -n "$SH" "$B/dl/storm-hdfs-1.2.4.jar"; cp -n "$SA" "$B/dl/storm-autocreds-1.2.4.jar"
if [ ! -f "$B/topo/hdfstopo.jar" ]; then
  H="$B/hadoop-2.6.5/share/hadoop"; ST="$B/apache-storm-1.2.4"; W=/tmp/sc_85_fetch_work
  rm -rf "$W"; mkdir -p "$W/fat" "$W/classes"
  JARS="$H/common/hadoop-common-2.6.5.jar $H/common/lib/hadoop-auth-2.6.5.jar $H/common/lib/hadoop-annotations-2.6.5.jar $H/hdfs/hadoop-hdfs-2.6.5.jar"
  for n in guava-11.0.2 commons-cli-1.2 commons-codec-1.4 commons-collections-3.2.2 commons-configuration-1.6 commons-io-2.4 commons-lang-2.6 commons-logging-1.1.3 commons-net-3.1 commons-httpclient-3.1 htrace-core-3.0.4 protobuf-java-2.5.0 jackson-core-asl-1.9.13 jackson-mapper-asl-1.9.13 avro-1.7.4 paranamer-2.3 snappy-java-1.0.4.1 xmlenc-0.52 jsr305-1.3.9 httpclient-4.2.5 httpcore-4.2.5 gson-2.2.4 apacheds-kerberos-codec-2.0.0-M15 apacheds-i18n-2.0.0-M15 api-asn1-api-1.0.0-M20 api-util-1.0.0-M20 commons-beanutils-core-1.8.0 commons-digester-1.8 commons-math3-3.1.1 commons-compress-1.4.1 xz-1.0; do JARS="$JARS $H/common/lib/$n.jar"; done
  JARS="$JARS $B/dl/storm-hdfs-1.2.4.jar $B/dl/storm-autocreds-1.2.4.jar"
  CP="$ST/lib/storm-core-1.2.4.jar:$(echo $JARS | tr ' ' ':')"
  "$JDK/bin/javac" -nowarn -cp "$CP" -d "$W/classes" /scenario/topo/src/HdfsTopo.java
  for j in $JARS; do (cd "$W/fat" && "$JDK/bin/jar" xf "$j"); done
  rm -rf "$W/fat/META-INF"/*.SF "$W/fat/META-INF"/*.RSA "$W/fat/META-INF"/*.DSA "$W/fat/META-INF/MANIFEST.MF"
  cp -r "$W/classes/." "$W/fat/"
  (cd "$W/fat" && "$JDK/bin/jar" cf "$B/topo/hdfstopo.jar" .)
fi
ls -la "$B/topo/hdfstopo.jar"
echo "fetch.sh done"
