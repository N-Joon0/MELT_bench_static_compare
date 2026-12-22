#!/bin/bash
# 27_IoTDB: run driver/ShowConfigNodes.java (leader detection via the ConfigNode RPC showConfigNodes, the call behind `show confignodes`).
# Compiled once into /work/scn against the pristine distribution lib (also in aj/rm legs: the client classes are not instrumented there).
# Usage: scn.sh <timeout_s> <exclude_port|-> <min_running_others> <port>...
set -u
J=/usr/lib/jvm/java-11-openjdk-amd64/bin
CP="/work/apache-iotdb-1.0.0-all-bin/lib/*"
O=/work/scn
if [ ! -s $O/ShowConfigNodes.class ] || [ /scenario/driver/ShowConfigNodes.java -nt $O/ShowConfigNodes.class ]; then
  mkdir -p $O && env -u JAVA_TOOL_OPTIONS $J/javac -nowarn -d $O -cp "$CP" /scenario/driver/ShowConfigNodes.java >&2 || { echo "scn: javac failed" >&2; exit 2; }
fi
exec env -u JAVA_TOOL_OPTIONS $J/java -Xmx64m -XX:ActiveProcessorCount=2 -cp "$O:$CP" ShowConfigNodes "$@"
