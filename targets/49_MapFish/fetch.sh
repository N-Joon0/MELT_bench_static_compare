#!/bin/bash
# Runs after sc.py fetch has placed print-servlet-2.1.2.war in base/ (mapfish-print#143: PDFCustomBlocks.addBackground opens a new PdfReader(backgroundPdf) per print job and never closes
# it). Second system: Apache Tomcat 9.0.98 (sha512 of the survey) is unpacked into base/apache-tomcat-9.0.98 and the war into webapps/print.
set -eu
B="/pristine"
W="$B/print-servlet-2.1.2.war"
[ -f "$W" ] || { echo "fetch.sh: $W missing (run sc.py fetch 49 first)" >&2; exit 1; }
T="$B/apache-tomcat-9.0.98"
if [ -d "$T" ]; then echo "tomcat already present"; else
  F="$(python3 -I "/sc/fetch_extra.py" https://archive.apache.org/dist/tomcat/tomcat-9/v9.0.98/bin/apache-tomcat-9.0.98.tar.gz sha512 07d87286e8ee84bb291069c596cf36233e56a14e3ecb6d65eea0fa7c7042ce5e75f5db31f210b96b6b25b80b34e626dd26c5a6ed5c052384a8587d62658b5e16)"
  tar -xzf "$F" -C "$B"
fi
if [ -d "$T/webapps/print/WEB-INF" ]; then echo "war already extracted"; else
  mkdir -p "$T/webapps/print"
  python3 -I -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$W" "$T/webapps/print"
fi
echo "fetch.sh done"
