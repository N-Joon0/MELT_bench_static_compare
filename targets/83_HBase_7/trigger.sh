#!/bin/bash
# 83_HBase_7 leak trigger (inside the target container). One table per session (2026-12-21): concurrent triggers on one shared table t1
# failed with TableNotEnabledException (58 of 60 at 20 sessions), so prepare.sh creates t1..t20 and each trigger takes the first free slot
# (non-blocking flock on /work/tmp/slot_<n>.lock) and runs Trig94 on table t<n>. Argument: the harness's unique trigger number.
set -u
# the output of the last trigger of each slot stays in /work/tmp/trig_slot_<n>.out (diagnosis)
for n in $(seq 1 20); do
  exec 9>/work/tmp/slot_$n.lock
  if flock -n 9; then
    JAVA_TOOL_OPTIONS=-XX:+IgnoreUnrecognizedVMOptions /usr/lib/jvm/java-11-openjdk-amd64/bin/java \
      -cp '/work/conf:/work/hbase-0.94.3/hbase-0.94.3.jar:/work/hbase-0.94.3/lib/*' \
      /scenario/driver/Trig94.java trigger "${1:-0}" t$n 2>&1 | tee /work/tmp/trig_slot_$n.out | grep -q 'available=true'
    exit $?
  fi
  exec 9>&-
done
echo "trigger: no free slot" >&2
exit 1
