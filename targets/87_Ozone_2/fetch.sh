#!/bin/bash
# Runs after sc.py fetch has extracted ozone-0.4.1-alpha (HDDS-2487). BOOT COMPATIBILITY (survey R20-04 step D): the stock jetty-util 9.3.24 cannot parse java.version 11.0.x.y, so the datanode
# dies at start. jetty-util-9.3.30 (Maven Central, sha1 of the published .sha1 file) is downloaded into base/extra and boot.sh swaps it in (share/ozone/lib + share/ozone/classpath/*.classpath).
set -eu
B="/pristine"
[ -d "$B/ozone-0.4.1-alpha" ] || { echo "fetch.sh: $B/ozone-0.4.1-alpha missing (run sc.py fetch 87 first)" >&2; exit 1; }
J=jetty-util-9.3.30.v20211001.jar
if [ -f "$B/extra/$J" ]; then echo "$J already present"; else
  T="$(python3 -I "/sc/fetch_extra.py" https://repo1.maven.org/maven2/org/eclipse/jetty/jetty-util/9.3.30.v20211001/$J sha1 92d2e21681dfb3b5e5167499618be51b25665266)"
  mkdir -p "$B/extra"
  cp "$T" "$B/extra/$J"
fi
echo "fetch.sh done"
