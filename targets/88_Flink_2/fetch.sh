#!/bin/bash
# Runs after sc.py fetch has extracted flink-1.13.5 (FLINK-24728: the bulk-writer OutputFormat of FileSystemTableSink never closes the output stream). The avro format factory is not
# part of the distribution and the bulk writer path needs a BulkWriter format: flink-sql-avro-1.13.5.jar (Maven Central, sha1 of the survey) is copied into lib/.
set -eu
D="/pristine/flink-1.13.5"
[ -d "$D/lib" ] || { echo "fetch.sh: $D/lib missing (run sc.py fetch 88 first)" >&2; exit 1; }
if [ -f "$D/lib/flink-sql-avro-1.13.5.jar" ]; then echo "avro jar already present"; else
  E="$(python3 -I "/sc/fetch_extra.py" https://repo1.maven.org/maven2/org/apache/flink/flink-sql-avro/1.13.5/flink-sql-avro-1.13.5.jar sha1 6d0b052cd3057514506349748bca92a995f543a0)"
  cp "$E" "$D/lib/"
fi
echo "fetch.sh done"
