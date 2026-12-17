#!/bin/bash
# 86_Ozone boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline|aj|rm> <fd_limit>
# Apache Hadoop Ozone 0.4.1-alpha (HDDS-2481): TarContainerPacker.includePath leaves the DirectoryStream of Files.list open on every replication download of a container from the datanode.
# One-node cluster of the survey: SCM, OM and datanode on localhost (conf written below, metadata and datanode dirs under /work/data, replication 1), jetty-util swapped by fetch.sh.
# ONLY the datanode is the leaking JVM: it alone is started from the tree of the mode (woven hadoop-hdds-container-service, RM agent) and carries the marker -Dmelt.node=dn (process_match); SCM and OM run from
# the pristine tree with the same fd limit (DEP_FD_LIMIT overrides it) and without EMFILE notes. Shipped heap, ActiveProcessorCount=4. State is wiped and SCM/OM initialised at every boot; prepare.sh creates
# container 1 (scmcli create) and compiles the download client.
# Modes: baseline = stock tree; aj = BASE leg (hadoop-hdds-container-service woven with the call-site timing aspect); rm = MELT leg (woven, statically instrumented by rm-all.jar, plus the RM javaagent).
set -u
MODE="${1:?baseline|aj|rm}"
FD_LIMIT="${2:?fd_limit}"
DEP_FD_LIMIT="${DEP_FD_LIMIT:-$FD_LIMIT}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
PRISTINE=/work/ozone-0.4.1-alpha
DIST=ozone-0.4.1-alpha
OPTS=()
case "$MODE" in
  baseline) ;;
  aj|rm)
    [ "$MODE" = "rm" ] && DIST="$DIST-melt" || DIST="$DIST-aj"
    M="/work/$DIST/melt"
    [ -f "$M/stamp.json" ] || { echo "BOOT_FAILED: $M/stamp.json missing (run scripts/rq/build_melt.py 86_Ozone)" >&2; exit 1; }
    BCP="$M/melt-aj.jar:$M/aspectjrt.jar"
    OPTS=(-Dmelt.aj.log="${AJ_LOG_FILE:-/logs/aj.bin}")
    if [ "$MODE" = "rm" ]; then
      BCP="$M/rm-all.jar:$BCP"
      mkdir -p "${RM_LOG_DIR:-/logs/rm}"
      OPTS+=(--add-opens java.base/sun.nio.ch=ALL-UNNAMED --add-opens java.base/sun.nio.fs=ALL-UNNAMED --add-opens java.base/java.io=ALL-UNNAMED
             "-javaagent:$M/rm-all.jar" -DLOG_BASE="${RM_LOG_DIR:-/logs/rm}" -DLOG_NAME=rm.log -DLOG_LEVEL=DEBUG
             "-Dlog4j2.configurationFile=jar:file:$M/rm-all.jar!/log4j2.xml" "-Drm.reclaimBatchSize=${RM_RECLAIM_BATCH:-102}")
      [ -z "${RM_EXTRA_OPTS:-}" ] || { read -ra _x <<< "$RM_EXTRA_OPTS"; OPTS+=("${_x[@]}"); }
    fi
    OPTS=("-Xbootclasspath/a:$BCP" "${OPTS[@]}")
    ;;
  *) echo "BOOT_FAILED: unsupported mode $MODE" >&2; exit 1 ;;
esac

# processes of an earlier boot may still run in this container: stop all and wait until they are gone
for _p in $(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/data /work/tmp
mkdir -p /work/run /work/data /work/tmp "$LOG_DIR/ozone"
C=/work/run/conf
mkdir -p $C
cp -r "$PRISTINE/etc/hadoop/." $C/
cat > $C/ozone-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>ozone.enabled</name><value>true</value></property>
  <property><name>ozone.om.address</name><value>localhost</value></property>
  <property><name>ozone.om.http-address</name><value>localhost:9874</value></property>
  <property><name>ozone.scm.names</name><value>localhost</value></property>
  <property><name>ozone.scm.client.address</name><value>localhost</value></property>
  <property><name>ozone.scm.block.client.address</name><value>localhost</value></property>
  <property><name>ozone.scm.datanode.address</name><value>localhost</value></property>
  <property><name>ozone.metadata.dirs</name><value>/work/data/meta</value></property>
  <property><name>ozone.scm.datanode.id</name><value>/work/data/datanode.id</value></property>
  <property><name>hdds.datanode.dir</name><value>/work/data/hdds</value></property>
  <property><name>dfs.container.ratis.datanode.storage.dir</name><value>/work/data/ratis</value></property>
  <property><name>ozone.replication</name><value>1</value></property>
</configuration>
EOC

# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (failed to create a child event loop, Too many open files (datanode)); results/boot_noapc_2026-12-08/86_Ozone_base.json.
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
oz() {  # <home> <args...>: run an ozone command of the given tree with the shared conf
  local home=$1; shift
  HADOOP_HOME="$home" OZONE_HOME="$home" HADOOP_CONF_DIR=$C HADOOP_LOG_DIR="$LOG_DIR/ozone" "$home/bin/ozone" "$@"
}
run_node() {  # <scm|om|dn> <home> <java opts...>: foreground JVM in a new session with the fd limit
  local n=$1 home=$2; shift 2
  local cmd; case "$n" in scm) cmd=scm ;; om) cmd=om ;; dn) cmd=datanode ;; esac
  local lim=$DEP_FD_LIMIT; [ "$n" = dn ] && lim=$FD_LIMIT
  ( cd /work/run; ulimit -n "$lim"
    [ "$n" = dn ] || unset EMFILE_NOTE_FILE
    export HADOOP_HOME="$home" OZONE_HOME="$home" HADOOP_CONF_DIR=$C HADOOP_LOG_DIR="$LOG_DIR/ozone/$n" HADOOP_ROOT_LOGGER=INFO,console HADOOP_PID_DIR="/work/run/pids/$n" HADOOP_IDENT_STRING="$n"
    mkdir -p "/work/run/pids/$n"
    export HADOOP_OPTS="$*"
    exec setsid "$home/bin/ozone" $cmd ) < /dev/null >> "$LOG_DIR/ozone/$n.out" 2>&1 &
}
oz "$PRISTINE" scm --init > "$LOG_DIR/ozone/scm_init.out" 2>&1 || { echo "BOOT_FAILED: scm --init" >&2; tail -5 "$LOG_DIR/ozone/scm_init.out" >&2; exit 1; }
run_node scm "$PRISTINE" -Dmelt.node=scm
for i in $(seq 1 90); do (exec 3<>/dev/tcp/127.0.0.1/9861) 2>/dev/null && break; sleep 1; done
oz "$PRISTINE" om --init > "$LOG_DIR/ozone/om_init.out" 2>&1 || { echo "BOOT_FAILED: om --init" >&2; tail -5 "$LOG_DIR/ozone/om_init.out" >&2; exit 1; }
run_node om "$PRISTINE" -Dmelt.node=om
run_node dn "/work/$DIST" -Dmelt.node=dn "${OPTS[@]}"
BOOT_OK="no"
for i in $(seq 1 120); do
  (exec 3<>/dev/tcp/127.0.0.1/9859) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/9862) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/melt.node=dn/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$LOG_DIR/ozone/dn.out" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/ozone/dn.out"
