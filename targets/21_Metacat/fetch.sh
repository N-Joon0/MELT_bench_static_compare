#!/bin/bash
# Runs after sc.py fetch has extracted metacat-bin-2.13.0 into base/ (NCEAS/metacat#1458: MNResourceHandler.getObject never closes the stream returned by MNodeService.get).
# Second systems (survey recipe, all checksums of the survey): Apache Tomcat 9.0.39 unpacked into base/apache-tomcat-9.0.39 with metacat.war extracted to webapps/metacat; postgresql-42.2.18.jar
# into tomcat/lib; jaxb-impl-2.2.11.jar and jaxb-core-2.2.11.jar into webapps/metacat/WEB-INF/lib (Metacat 2.13 expects Java 8; without them the d1 REST layer fails on JDK 11).
# PostgreSQL itself is installed by apt inside the container by boot.sh (Ubuntu 22.04 postgresql-14; the survey used 14.24-0ubuntu0.22.04.1).
set -eu
B="/pristine"
W="$B/metacat.war"
[ -f "$W" ] || { echo "fetch.sh: $W missing (run sc.py fetch 21 first)" >&2; exit 1; }
T="$B/apache-tomcat-9.0.39"
if [ -d "$T" ]; then echo "tomcat already present"; else
  F="$(python3 -I "/sc/fetch_extra.py" https://archive.apache.org/dist/tomcat/tomcat-9/v9.0.39/bin/apache-tomcat-9.0.39.tar.gz sha512 307ca646bac267e529fb0862278f7133fe80813f0af64a44aed949f4c7a9a98aeb9bd7f08b087645b40c6fefdd3a7fe519e4858a3dbf0a19c38c53704f92b575)"
  tar -xzf "$F" -C "$B"
fi
if [ -d "$T/webapps/metacat/WEB-INF" ]; then echo "war already extracted"; else
  mkdir -p "$T/webapps/metacat"
  python3 -I -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$W" "$T/webapps/metacat"
fi
M=https://repo1.maven.org/maven2
if [ ! -f "$T/lib/postgresql-42.2.18.jar" ]; then
  cp "$(python3 -I "/sc/fetch_extra.py" $M/org/postgresql/postgresql/42.2.18/postgresql-42.2.18.jar sha1 a0a9c1d43c7727eeaf1b729477891185d3c71751)" "$T/lib/postgresql-42.2.18.jar"
fi
L="$T/webapps/metacat/WEB-INF/lib"
if [ ! -f "$L/jaxb-impl-2.2.11.jar" ]; then
  cp "$(python3 -I "/sc/fetch_extra.py" $M/com/sun/xml/bind/jaxb-impl/2.2.11/jaxb-impl-2.2.11.jar sha1 a49ce57aee680f9435f49ba6ef427d38c93247a6)" "$L/jaxb-impl-2.2.11.jar"
fi
if [ ! -f "$L/jaxb-core-2.2.11.jar" ]; then
  cp "$(python3 -I "/sc/fetch_extra.py" $M/com/sun/xml/bind/jaxb-core/2.2.11/jaxb-core-2.2.11.jar sha1 c3f87d654f8d5943cd08592f3f758856544d279a)" "$L/jaxb-core-2.2.11.jar"
fi
echo "fetch.sh done"
