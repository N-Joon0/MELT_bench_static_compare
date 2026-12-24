#!/bin/bash
# ss88.sh <unique> <k>: one sql-client session, one batch job with k avro filesystem sinks (statement set)
u=$1; k=$2; f=/work/tmp/ss_$u.sql
{ echo "SET execution.runtime-mode = batch;"; echo "SET table.dml-sync = true;"
  for i in $(seq 0 $((k-1))); do echo "CREATE TABLE s$i (id BIGINT, name STRING) WITH ('connector'='filesystem','path'='file:///work/out3/s$i','format'='avro');"; done
  echo "BEGIN STATEMENT SET;"
  for i in $(seq 0 $((k-1))); do echo "INSERT INTO s$i VALUES (1,'a');"; done
  echo "END;"; } > $f
/work/flink-1.13.5/bin/sql-client.sh embedded -f $f > $f.out 2>&1; rc=$?
grep -q 'Exception' $f.out && { tail -5 $f.out >&2; exit 1; }
rm -f $f $f.out; exit $rc
