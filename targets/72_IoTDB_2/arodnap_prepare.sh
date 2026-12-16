#!/bin/bash
# Build fix on the COPY of the source tree (cwd /w), see targets/7_Artemis_2/arodnap_prepare.sh. src/<target> is never changed.
# Keep the Java modules the server needs (tsfile .. server). The connector, example, python/cpp client and distribution modules pull in
# dependencies that do not resolve any more (hive-exec -> pentaho-aggdesigner-algorithm) or need other toolchains, and hold no leak file.
set -eu
for m in example grafana spark-tsfile hadoop spark-iotdb-connector flink-tsfile-connector flink-iotdb-connector distribution hive-connector cluster cross-tests zeppelin-interpreter client-py compile-tools client-cpp; do
  sed -i "/^ *<module>$m<\/module>/d" pom.xml
done
