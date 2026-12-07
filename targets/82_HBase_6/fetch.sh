#!/bin/bash
# Runs after sc.py fetch has extracted HBase 2.3.6. Changes the pristine tree under /pristine (the run tree /work is copied from it):
#  1. jetty-util-9.3.28 -> 9.3.30.v20211001 (Maven Central, sha1 checked): Jetty's JavaVersion cannot parse the 4-part java.version of the patched JDK 11.0.33.1, the master dies at boot
#     (the original jar is kept in base/jar_orig/, outside lib/);
#  2. the test coprocessor src/LeakObs.java is compiled into <dist>/co (the reporter's setup of HBASE-26533: a Get on row LEAK opens an InternalScan with checkOnlyMemStore() on the region;
#     HBase has no caller of InternalScan of its own). boot.sh puts <dist>/co on HBASE_CLASSPATH and registers the class in hbase-site.xml.
set -eu
S=/scenario
D="/pristine/hbase-2.3.6"
C="/cache/maven"
[ -d "$D/lib" ] || { echo "fetch.sh: $D missing (run sc.py fetch first)" >&2; exit 1; }
mkdir -p "$C" "/pristine/jar_orig"
f=jetty-util-9.3.30.v20211001.jar
sha1=92d2e21681dfb3b5e5167499618be51b25665266
if [ ! -f "$C/$f" ]; then curl -fsSL "https://repo1.maven.org/maven2/org/eclipse/jetty/jetty-util/9.3.30.v20211001/$f" -o "$C/$f.part"; mv "$C/$f.part" "$C/$f"; fi
[ "$(sha1sum "$C/$f" | cut -d' ' -f1)" = "$sha1" ] || { echo "fetch.sh: sha1 mismatch for $f" >&2; rm -f "$C/$f"; exit 1; }
if [ -f "$D/lib/jetty-util-9.3.28.v20191105.jar" ]; then
  mv "$D/lib/jetty-util-9.3.28.v20191105.jar" "/pristine/jar_orig/"
  cp "$C/$f" "$D/lib/$f"
  echo "jetty-util swapped"
fi
mkdir -p "$D/co"
"${JAVA_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}/bin/javac" -nowarn -d "$D/co" -cp "$D/lib/*" "$S/src/LeakObs.java"
echo "compiled LeakObs into $D/co"
