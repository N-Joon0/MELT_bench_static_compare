#!/bin/bash
# 45_Hadoop_7 normal triggers (S8 search 2026-12-15). Runs INSIDE the target container (exec adapter). Usage: normal_hdfs.sh <kind> <unique>
# Every kind is one fresh `hdfs dfs ...` client JVM (like the leak trigger) on a file whose block AND meta file are intact (/nrm_ok, created on first use under a lock;
# prepare.sh deleted the meta file of /f1 only, which the leak trigger reads). Exit 0 = success.
set -u
KIND="${1:?kind}"; U="${2:?unique}"
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export HADOOP_CONF_DIR=/work/run/conf
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=2"
H=/work/hadoop-3.5.0/bin/hdfs
T=/work/tmp/nrm
mkdir -p "$T"
(
  flock 9
  if ! $H dfs -test -e /nrm_ok >/dev/null 2>&1; then
    head -c 1024 /dev/zero | tr '\0' 'b' > "$T/ok.dat"
    $H dfs -put -f "$T/ok.dat" /nrm_ok >/dev/null 2>&1 || exit 91
  fi
) 9>"$T/state.lock" || exit 91
case "$KIND" in
  cat_ok)      $H dfs -cat /nrm_ok > /dev/null 2>&1 ;;                                              # short-circuit read, intact meta (same path as the leak trigger)
  cat_remote)  $H dfs -Ddfs.client.read.shortcircuit=false -cat /nrm_ok > /dev/null 2>&1 ;;       # read through the DataNode data transfer
  get)         $H dfs -get -f /nrm_ok "$T/get_$U.dat" >/dev/null 2>&1; rc=$?; rm -f "$T/get_$U.dat" "$T/.get_$U.dat.crc"; exit $rc ;;
  checksum)    $H dfs -checksum /nrm_ok > /dev/null 2>&1 ;;
  tail)        $H dfs -tail /nrm_ok > /dev/null 2>&1 ;;
  text)        $H dfs -text /nrm_ok > /dev/null 2>&1 ;;
  put)         head -c 1024 /dev/zero | tr '\0' 'c' > "$T/put_$U.dat"; $H dfs -put -f "$T/put_$U.dat" /nrm_put >/dev/null 2>&1; rc=$?; rm -f "$T/put_$U.dat"; exit $rc ;;
  cp)          $H dfs -cp -f /nrm_ok /nrm_cp >/dev/null 2>&1 ;;
  append)      head -c 16 /dev/zero | tr '\0' 'd' > "$T/app_$U.dat"; $H dfs -appendToFile "$T/app_$U.dat" /nrm_app >/dev/null 2>&1; rc=$?; rm -f "$T/app_$U.dat"; exit $rc ;;
  *) echo "unknown kind $KIND" >&2; exit 92 ;;
esac
