#!/bin/bash
# 60_Hadoop_12 normal triggers (S8 search 2026-12-15). Runs INSIDE the target container (exec adapter). Usage: normal_dfs.sh <kind> <unique>
# One Kerberos (SASL GSSAPI) client connection to the NameNode like the leak trigger (driver/trig.sh), but WITHOUT the strace fault injection: the NameNode reloads the variable whitelist
# file normally and closes the FileReader. Own ticket cache per trigger (several sessions run in parallel). NameNode-only operations (no DataNode in this scenario).
set -u
KIND="${1:?kind}"; U="${2:?unique}"
. /work/tmp/env.sh
export KRB5CCNAME="/work/tmp/krb5cc_nrm_$U"
H=/work/hadoop-2.6.5/bin/hdfs
export HADOOP_ROOT_LOGGER=ERROR,console
# read-only kinds run as hdfsuser (same principal as the leak trigger); kinds that write run as the NameNode's own principal nn/<host> (short name nn = the HDFS superuser: it owns "/").
case "$KIND" in
  ls|stat|du|count|test) P=hdfsuser@EXAMPLE.COM; KT=/work/krb/hdfsuser.keytab ;;
  *) P="nn/$(hostname)@EXAMPLE.COM"; KT=/work/krb/nn.keytab ;;
esac
kinit -kt "$KT" "$P" || exit 2
case "$KIND" in
  ls)       $H dfs -ls / > /dev/null 2>&1 ;;
  mkdir)    $H dfs -mkdir -p "/nrm/d_$U" > /dev/null 2>&1 && $H dfs -rm -r -f -skipTrash "/nrm/d_$U" > /dev/null 2>&1 ;;
  touchz)   $H dfs -mkdir -p /nrm > /dev/null 2>&1; $H dfs -touchz "/nrm/t_$U" > /dev/null 2>&1 && $H dfs -rm -f -skipTrash "/nrm/t_$U" > /dev/null 2>&1 ;;
  stat)     $H dfs -stat / > /dev/null 2>&1 ;;
  du)       $H dfs -du -s / > /dev/null 2>&1 ;;
  count)    $H dfs -count / > /dev/null 2>&1 ;;
  test)     $H dfs -test -d / > /dev/null 2>&1 ;;
  chmod)    $H dfs -mkdir -p /nrm > /dev/null 2>&1; $H dfs -chmod 755 /nrm > /dev/null 2>&1 ;;
  report)   $H dfsadmin -report > /dev/null 2>&1 ;;
  metasave) $H dfsadmin -metasave "nrm_$U.out" > /dev/null 2>&1 ;;
  rollEdits) $H dfsadmin -rollEdits > /dev/null 2>&1 ;;
  *) echo "unknown kind $KIND" >&2; exit 92 ;;
esac
RC=$?
rm -f "$KRB5CCNAME"
exit $RC
