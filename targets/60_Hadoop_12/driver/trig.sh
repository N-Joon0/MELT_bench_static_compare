#!/bin/bash
# 60_Hadoop_12 trigger: one Kerberos (SASL GSSAPI) client connection to the NameNode: hdfs dfs -ls / as hdfsuser. While strace (attached to the NameNode only for this trigger, one tracer
# per process, so serialised with flock) fails the read of the variable whitelist file with EIO, the IPC server reloads that file (cache.secs=1) and the FileReader stays open.
set -u
exec 9>/work/tmp/trig.lock
flock 9
. /work/tmp/env.sh
NN=$(cat /work/pids/nn.pid)
kinit -kt /work/krb/hdfsuser.keytab hdfsuser@EXAMPLE.COM || exit 2
strace -f -qq -p "$NN" -P /work/whitelist_var -e trace=openat,read,close -e inject=read:error=EIO -o /dev/null &
SP=$!
sleep 1.5
HADOOP_ROOT_LOGGER=ERROR,console /work/hadoop-2.6.5/bin/hdfs dfs -ls / > /dev/null 2>&1
RC=$?
kill -INT "$SP" 2>/dev/null
wait "$SP" 2>/dev/null
exit $RC
