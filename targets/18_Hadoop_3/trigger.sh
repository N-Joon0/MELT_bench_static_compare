#!/bin/bash
# runs INSIDE the target container (exec adapter). Usage: trigger.sh <unique>
# Submits a zero-map job (wordcount over an empty input directory) to the JobTracker with the examples jar of the PRISTINE tree (/work/hadoop-0.15.3: the client must not run the
# woven server jars). The client has its own log directory, so it does not write into the server's job history.
set -u
U="${1:?unique}"
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export HADOOP_LOG_DIR=/work/client_logs HADOOP_PID_DIR=/work/client_logs
mkdir -p "$HADOOP_LOG_DIR" /work/emptyin /work/out
cd /work/hadoop-0.15.3 || exit 90
bin/hadoop jar hadoop-0.15.3-examples.jar wordcount /work/emptyin "/work/out/o$U" > "/work/client_logs/c_$U.out" 2>&1
RC=$?
[ $RC -eq 0 ] && rm -f "/work/client_logs/c_$U.out" || tail -n 5 "/work/client_logs/c_$U.out"
exit $RC
