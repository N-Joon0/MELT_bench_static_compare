#!/bin/bash
# Runs after sc.py fetch (SC only). Source of the leak module: no hadoop-3.2.4-src.tar.gz is in the local cache, and the shipped distribution carries the sources of
# hadoop-yarn-common (share/hadoop/yarn/sources/hadoop-yarn-common-3.2.4-sources.jar, the source MELT_bench used for its oracle). recipe source.in_dist copies
# share/hadoop/yarn/sources into /src/hadoop-3.2.4; this script unpacks the hadoop-yarn-common sources jar at the path the module has in the Hadoop source tree
# (hadoop-yarn-project/hadoop-yarn/hadoop-yarn-common/src/main/java), so leak_files and the upstream fix.patch use the upstream paths unchanged.
set -eu
R=/src/hadoop-3.2.4
J="$R/share/hadoop/yarn/sources/hadoop-yarn-common-3.2.4-sources.jar"
D="$R/hadoop-yarn-project/hadoop-yarn/hadoop-yarn-common/src/main/java"
[ -f "$J" ] || { echo "fetch.sh: $J missing (source.in_dist copy)" >&2; exit 1; }
if [ -f "$D/org/apache/hadoop/yarn/logaggregation/filecontroller/ifile/IndexedFileAggregatedLogsBlock.java" ]; then echo "yarn-common sources present"; else
  mkdir -p "$D"
  unzip -q -o "$J" -x 'META-INF/*' -d "$D"
  echo "unpacked $(basename "$J") into $D"
fi
echo "fetch.sh done"
