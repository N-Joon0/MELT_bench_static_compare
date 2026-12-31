#!/bin/bash
# Runs after sc.py fetch has extracted accumulo-1.7.2 (ACCUMULO-4317). Port of the MELT_bench fetch.sh. Second systems of the survey (R06-19), checksummed archives (published .sha512)
# extracted next to Accumulo under /pristine (the run tree /work is copied from it): ZooKeeper 3.4.14 (/work/zookeeper-3.4.14, standalone server) and Hadoop 2.10.2
# (/work/hadoop-2.10.2: only its client jars are used, no HDFS daemon; the Accumulo volume is file:///work/run/acc-vol as in the survey).
# Both trees are on the compile class path of the swap (recipe compile_classpath_dirs), never swapped into.
set -eu
P=/pristine
if [ -d "$P/zookeeper-3.4.14/bin" ]; then echo "zookeeper present"; else
  F="$(python3 -I /sc/fetch_extra.py https://archive.apache.org/dist/zookeeper/zookeeper-3.4.14/zookeeper-3.4.14.tar.gz sha512 b2e03d95f8cf18b97a46e2f53871cef5a5da9d5d80b97009375aed7fb35368c440ca944c7e8b64efabbc065f6fb98bb86239f7c1491f0490efc71876d5a7f424)"
  tar -xzf "$F" -C "$P" --exclude='zookeeper-3.4.14/docs' --exclude='zookeeper-3.4.14/src' --exclude='zookeeper-3.4.14/zookeeper-*/src'
fi
if [ -d "$P/hadoop-2.10.2/bin" ]; then echo "hadoop present"; else
  F="$(python3 -I /sc/fetch_extra.py https://archive.apache.org/dist/hadoop/common/hadoop-2.10.2/hadoop-2.10.2.tar.gz sha512 13e95907073d815e3f86cdcc24193bb5eec0374239c79151923561e863326988c7f32a05fb7a1e5bc962728deb417f546364c2149541d6234221b00459154576)"
  tar -xzf "$F" -C "$P" --exclude='hadoop-2.10.2/share/doc'
fi
test -x "$P/zookeeper-3.4.14/bin/zkServer.sh"
test -x "$P/hadoop-2.10.2/bin/hadoop"
test -x "$P/accumulo-1.7.2/bin/accumulo"
echo "fetch.sh done"
