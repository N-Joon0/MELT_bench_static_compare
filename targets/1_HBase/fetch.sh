#!/bin/bash
# Runs after sc.py fetch has extracted hbase-2.4.0 (HBASE-25287). Port of the MELT_bench fetch.sh. Second system of the survey: Hadoop 3.3.0 HDFS (NameNode + DataNode,
# replication 1; HBase 2.4.0 bundles a Hadoop 2.10 client), checksummed archive (published .sha512) extracted next to HBase into /pristine/hadoop-3.3.0 (run tree /work/hadoop-3.3.0).
set -eu
P=/pristine
if [ -d "$P/hadoop-3.3.0/bin" ]; then echo "hadoop present"; else
  F="$(python3 -I /sc/fetch_extra.py https://archive.apache.org/dist/hadoop/common/hadoop-3.3.0/hadoop-3.3.0.tar.gz sha512 9ac5a5a8d29de4d2edfb5e554c178b04863375c5644d6fea1f6464ab4a7e22a50a6c43253ea348edbd114fc534dcde5bdd2826007e24b2a6b0ce0d704c5b4f5b)"
  tar -xzf "$F" -C "$P" --exclude='hadoop-3.3.0/share/doc'
fi
test -x "$P/hadoop-3.3.0/bin/hdfs"
test -x "$P/hbase-2.4.0/bin/hbase-daemon.sh"
echo "fetch.sh done"
