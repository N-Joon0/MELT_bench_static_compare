#!/bin/bash
# Runs after sc.py fetch has extracted the IoTDB 0.12.1 server. Two settings of the survey (IOTDB-1574 ticket setup) are written into conf/iotdb-engine.properties of the pristine tree:
#  compaction_strategy=NO_COMPACTION (the reporter's setting; with the default LEVEL_COMPACTION the merge of two files closes the leaked reader of a merged file) and
#  avg_series_point_number_threshold=1 (every inserted point is flushed from the memtable into the still unsealed TsFile, so that a query reads a flushed chunk through the file reader).
set -eu
F="/pristine/apache-iotdb-0.12.1-server-bin/conf/iotdb-engine.properties"
[ -f "$F" ] || { echo "fetch.sh: $F missing (run sc.py fetch first)" >&2; exit 1; }
sed -i 's/^# avg_series_point_number_threshold=10000$/avg_series_point_number_threshold=1/; s/^# compaction_strategy=LEVEL_COMPACTION$/compaction_strategy=NO_COMPACTION/' "$F"
grep -q '^avg_series_point_number_threshold=1$' "$F" && grep -q '^compaction_strategy=NO_COMPACTION$' "$F" || { echo "fetch.sh: settings not written" >&2; exit 1; }
echo "wrote settings into $F"
