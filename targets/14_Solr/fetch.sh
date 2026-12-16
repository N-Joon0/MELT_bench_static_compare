#!/bin/bash
# Runs after sc.py fetch has extracted apache-solr-3.5.0 (SOLR-3xxx: ShowFileRequestHandler.getFileContents leaves admin-extra.html open). The shipped Jetty 6 JSP compiler
# (example/lib/jsp-2.1/core-3.1.1.jar, old Eclipse JDT) cannot read JDK 11 class files (admin/ answers HTTP 500), so it is moved out of lib/jsp-2.1 and ecj 3.18.0 (sha1 of the survey) is added.
set -eu
D="/pristine/apache-solr-3.5.0/example"
[ -d "$D/lib/jsp-2.1" ] || { echo "fetch.sh: $D/lib/jsp-2.1 missing (run sc.py fetch 14 first)" >&2; exit 1; }
if [ -f "$D/lib/jsp-2.1/ecj-3.18.0.jar" ]; then echo "ecj already present"; else
  E="$(python3 -I "/sc/fetch_extra.py" https://repo1.maven.org/maven2/org/eclipse/jdt/ecj/3.18.0/ecj-3.18.0.jar sha1 4d5d0911b30db24c8eb844702c8adf8e434314ff)"
  mkdir -p "$D/lib/jsp-2.1.moved"
  [ -f "$D/lib/jsp-2.1/core-3.1.1.jar" ] && mv "$D/lib/jsp-2.1/core-3.1.1.jar" "$D/lib/jsp-2.1.moved/"
  cp "$E" "$D/lib/jsp-2.1/"
fi
echo "fetch.sh done"
