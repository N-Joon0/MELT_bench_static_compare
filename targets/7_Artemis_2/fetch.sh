#!/bin/bash
# Runs after sc.py fetch has extracted the Artemis 1.4.0 distribution. The shipped launcher needs the JAXB classes that JDK 11 no longer has
# (NoClassDefFoundError javax/xml/bind/JAXBContext): the five pinned jars of the survey (Maven Central, sha1 checked) are added to the distribution's lib/.
# This changes the pristine tree under pristine/ (not tracked); scripts/rq/the run tree work/<target> is copied from it.
set -eu
D="/pristine/apache-artemis-1.4.0/lib"
C="/cache/maven"
[ -d "$D" ] || { echo "fetch.sh: $D missing (run sc.py fetch first)" >&2; exit 1; }
mkdir -p "$C"
M=https://repo1.maven.org/maven2
while read -r path sha1; do
  f="$(basename "$path")"
  if [ ! -f "$C/$f" ]; then curl -fsSL "$M/$path" -o "$C/$f.part"; mv "$C/$f.part" "$C/$f"; fi
  [ "$(sha1sum "$C/$f" | cut -d' ' -f1)" = "$sha1" ] || { echo "fetch.sh: sha1 mismatch for $f" >&2; rm -f "$C/$f"; exit 1; }
  [ -f "$D/$f" ] || cp "$C/$f" "$D/$f"
  echo "ok $f"
done <<'LIST'
javax/xml/bind/jaxb-api/2.3.1/jaxb-api-2.3.1.jar 8531ad5ac454cc2deb9d4d32c40c4d7451939b5d
com/sun/xml/bind/jaxb-impl/2.3.1/jaxb-impl-2.3.1.jar a1a12b85ba1435b4189e065f7dafcc3fb9410d38
javax/activation/javax.activation-api/1.2.0/javax.activation-api-1.2.0.jar 85262acf3ca9816f9537ca47d5adeabaead7cb16
com/sun/istack/istack-commons-runtime/3.0.7/istack-commons-runtime-3.0.7.jar c197c86ceec7318b1284bffb49b54226ca774003
org/glassfish/jaxb/txw2/2.3.1/txw2-2.3.1.jar a09d2c48d3285f206fafbffe0e50619284e92126
LIST
