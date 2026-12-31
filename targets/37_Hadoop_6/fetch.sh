#!/bin/bash
# Runs after sc.py fetch has extracted hadoop-3.2.1 (lead R08-01). Changes the pristine tree under /pristine (the run tree /work is copied from it). Port of the MELT_bench fetch.sh:
#  1. jetty-util-9.3.24 -> 9.3.30.v20211001 in common/lib and hdfs/lib (Maven Central, sha1 checked): Jetty 9.3.24 rejects the 4-part java.version of the patched JDK (the originals go to /pristine/jar_orig/, outside the dist tree);
#  2. javax.activation-api-1.2.0.jar (Maven Central, sha1 checked) added to common/lib (JDK 11 has no javax.activation; the ResourceManager and JobHistory web apps need it).
# Both are the additions of the survey (it also could not boot 3.2.1 on the image JDK 11 without them).
set -eu
S=/scenario
D=/pristine/hadoop-3.2.1
C=/cache/maven
[ -d "$D/share/hadoop/common/lib" ] || { echo "fetch.sh: $D missing (run sc.py fetch first)" >&2; exit 1; }
mkdir -p "$C" /pristine/jar_orig
get() {  # <url> <sha1> <file>
  if [ ! -f "$C/$3" ]; then curl -fsSL "$1/$3" -o "$C/$3.part"; mv "$C/$3.part" "$C/$3"; fi
  [ "$(sha1sum "$C/$3" | cut -d' ' -f1)" = "$2" ] || { echo "fetch.sh: sha1 mismatch for $3 (kept in $C)" >&2; exit 1; }
}
get https://repo1.maven.org/maven2/org/eclipse/jetty/jetty-util/9.3.30.v20211001 92d2e21681dfb3b5e5167499618be51b25665266 jetty-util-9.3.30.v20211001.jar
get https://repo1.maven.org/maven2/javax/activation/javax.activation-api/1.2.0 85262acf3ca9816f9537ca47d5adeabaead7cb16 javax.activation-api-1.2.0.jar
for d in common/lib hdfs/lib; do
  for old in "$D/share/hadoop/$d"/jetty-util-9.3.24*.jar; do
    [ -e "$old" ] || continue
    mv "$old" "/pristine/jar_orig/$(echo "$d" | tr / _)__$(basename "$old")"
    cp "$C/jetty-util-9.3.30.v20211001.jar" "$D/share/hadoop/$d/"
    echo "swapped $old"
  done
done
[ -f "$D/share/hadoop/common/lib/javax.activation-api-1.2.0.jar" ] || cp "$C/javax.activation-api-1.2.0.jar" "$D/share/hadoop/common/lib/"
echo "fetch.sh done"
