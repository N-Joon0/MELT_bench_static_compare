#!/bin/bash
# Runs after sc.py fetch has extracted Hadoop 0.15.3. The shipped conf/hadoop-site.xml is empty; with it a job runs in the LocalJobRunner and no JobTracker exists. The survey setup is written here:
# mapred.job.tracker=localhost:9001 (only the JobTracker runs: local file system, no TaskTracker, no NameNode; a zero-map job needs no task) and hadoop.tmp.dir=/work/hadoop-tmp.
# The file is in the pristine tree, so both legs and the client (which runs from the pristine tree) read it.
set -eu
C="/pristine/hadoop-0.15.3/conf/hadoop-site.xml"
[ -d "$(dirname "$C")" ] || { echo "fetch.sh: $(dirname "$C") missing (run sc.py fetch first)" >&2; exit 1; }
cat > "$C" <<'XML'
<?xml version="1.0"?>
<?xml-stylesheet type="text/xsl" href="configuration.xsl"?>
<configuration>
  <property><name>mapred.job.tracker</name><value>localhost:9001</value></property>
  <property><name>hadoop.tmp.dir</name><value>/work/hadoop-tmp</value></property>
</configuration>
XML
echo "wrote $C"
