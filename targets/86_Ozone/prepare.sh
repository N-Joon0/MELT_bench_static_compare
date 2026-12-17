#!/bin/bash
# 86_Ozone prepare (once after the health check, inside the container): create container 1 on the datanode through SCM (`ozone scmcli create`, retried until the datanode is registered and the pipeline is
# open) and compile the download client driver/Dl.java against share/ozone/lib/* into /work/tmp/classes.
set -eu
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64 JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
export HADOOP_HOME=/work/ozone-0.4.1-alpha OZONE_HOME=/work/ozone-0.4.1-alpha HADOOP_CONF_DIR=/work/run/conf HADOOP_LOG_DIR=/logs/ozone/client HADOOP_ROOT_LOGGER=WARN,console
Z=$HADOOP_HOME/bin/ozone
ok=no
for i in $(seq 1 60); do
  if $Z scmcli create > /work/tmp/scmcli_create.out 2>&1; then ok=yes; break; fi
  sleep 3
done
tail -n 5 /work/tmp/scmcli_create.out
[ "$ok" = yes ] || { echo "prepare: scmcli create failed" >&2; exit 1; }
mkdir -p /work/tmp/classes
$JAVA_HOME/bin/javac -cp "$HADOOP_HOME/share/ozone/lib/*" -d /work/tmp/classes /scenario/driver/Dl.java 2>&1 | grep -v "Picked up" || true
[ -f /work/tmp/classes/Dl.class ] || { echo "prepare: Dl.class missing" >&2; exit 1; }
echo "prepare done"
