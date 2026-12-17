#!/bin/bash
# inside the container: shell.sh "<flume shell command>" ; runs one command of the flume shell against the local master
set -u
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64
export PATH=$JAVA_HOME/bin:$PATH
export FLUME_LOG_DIR=/logs FLUME_PID_DIR=/work/run FLUME_HOME=/work/flume-0.9.1+29
cd /work/flume-0.9.1+29
bin/flume shell -c localhost -e "$1"
