#!/bin/bash
# Runs after sc.py fetch has extracted zeppelin-0.12.0-bin-all (ZEPPELIN-6256: SparkInterpreterLauncher.detectSparkScalaVersion leaves the output file of `spark-submit --version` open).
# Second system: Apache Spark 3.5.3 (hadoop3 build, sha512 of the survey) is unpacked into base/spark-3.5.3-bin-hadoop3; the Spark interpreter runs in local mode.
set -eu
B="/pristine"
[ -d "$B/zeppelin-0.12.0-bin-all" ] || { echo "fetch.sh: zeppelin tree missing in $B (run sc.py fetch 10 first)" >&2; exit 1; }
if [ -d "$B/spark-3.5.3-bin-hadoop3" ]; then echo "spark already present"; else
  F="$(python3 -I "/sc/fetch_extra.py" https://archive.apache.org/dist/spark/spark-3.5.3/spark-3.5.3-bin-hadoop3.tgz sha512 3b041e538282c15ad3b0ab2f05d558e1be2d16e047c2a98ca9c08176c4a50e7101bd2199aec97a66fdabf4b3f490c2c1cefd547bbe35a1b3e3143e066948ee6d)"
  tar -xzf "$F" -C "$B"
fi
echo "fetch.sh done"
