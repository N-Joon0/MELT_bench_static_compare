#!/bin/bash
# Runs after sc.py fetch has extracted ozone-0.4.1-alpha (HDDS-2481). Changes the pristine tree under base/ (not tracked; build_melt.py copies it into both legs, "mirror" also into MELT/):
#  jetty-util-9.3.24 -> 9.3.30.v20211001 in share/ozone/lib and in every share/ozone/classpath/*.classpath file (Maven Central, sha1 checked): the stock Jetty rejects the 4-part java.version of the
#  patched JDK (JavaVersion.parseJDK9, the datanode exits). The original jar goes to base/jar_orig/.
set -eu
S=/pristine
D="$S/ozone-0.4.1-alpha"
C="/cache/maven"
[ -d "$D/share/ozone/lib" ] || { echo "fetch.sh: $D missing (run sc.py fetch 86 first)" >&2; exit 1; }
mkdir -p "$C" "$S/jar_orig"
J=jetty-util-9.3.30.v20211001.jar
if [ ! -f "$C/$J" ]; then curl -fsSL "https://repo1.maven.org/maven2/org/eclipse/jetty/jetty-util/9.3.30.v20211001/$J" -o "$C/$J.part"; mv "$C/$J.part" "$C/$J"; fi
[ "$(sha1sum "$C/$J" | cut -d' ' -f1)" = "92d2e21681dfb3b5e5167499618be51b25665266" ] || { echo "fetch.sh: sha1 mismatch for $J (kept in $C)" >&2; exit 1; }
for old in "$D"/share/ozone/lib/jetty-util-9.3.24*.jar; do
  [ -e "$old" ] || continue
  mv "$old" "$S/jar_orig/$(basename "$old")"
  cp "$C/$J" "$D/share/ozone/lib/"
  echo "swapped $old"
done
for f in "$D"/share/ozone/classpath/*.classpath; do
  sed -i 's/jetty-util-9\.3\.24\.v20180605\.jar/jetty-util-9.3.30.v20211001.jar/g' "$f"
done
echo "fetch.sh done"
