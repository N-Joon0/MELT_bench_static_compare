#!/bin/bash
# 79_Hadoop_16 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Hadoop 3.2.0 ResourceManager with HA on (YARN-9714): ZKRMStateStore.initInternal opens a ZooKeeper (Curator) connection when the RM has no shared ZKManager (automatic
# failover off), closeInternal only closes it when HA is disabled, so every transition to standby leaves one connection (4 fds: socket, epoll, 2 pipes) open.
# Second process: ZooKeeper 3.4.13 of the hadoop-common library jar (pristine tree, never woven), config etc/hadoop/zoo.cfg (127.0.0.1:2181, maxClientCnxns=0). The RM is the only
# woven / RM process. The fd limit applies to both JVMs; ZooKeeper does not write EMFILE notes (EMFILE_NOTE_FILE unset for it).
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
# Heap of the RM: yarn's shipped default (no flag of ours).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
PRISTINE=/work/hadoop-3.2.0
DIST=hadoop-3.2.0
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# processes of an earlier boot may still run in this container: stop both and wait until they are gone
pkill -9 -f "ZooKeeperServerMain" >/dev/null 2>&1
pkill -9 -f "resourcemanager.ResourceManager" >/dev/null 2>&1
for _w in $(seq 1 30); do pgrep -f "ZooKeeperServerMain|resourcemanager.ResourceManager" >/dev/null 2>&1 || break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run/zk /work/run/tmp /work/tmp "$LOG_DIR/hadoop"
export JAVA_TOOL_OPTIONS=""
TS="$(date +%s)"
( cd /work/run; unset EMFILE_NOTE_FILE; ulimit -n "$FD_LIMIT"
  exec setsid "$JAVA_HOME/bin/java" -Dlog4j.configuration=file:$PRISTINE/etc/hadoop/log4j.properties -Dhadoop.log.dir="$LOG_DIR/hadoop" -Dhadoop.log.file=zk.log \
    -cp "$PRISTINE/share/hadoop/common/lib/*:$PRISTINE/etc/hadoop" org.apache.zookeeper.server.ZooKeeperServerMain $PRISTINE/etc/hadoop/zoo.cfg ) < /dev/null > "$LOG_DIR/zk_${MODE}_${TS}.out" 2>&1 &
for i in $(seq 1 30); do (exec 3<>/dev/tcp/127.0.0.1/2181) 2>/dev/null && break; sleep 1; done

H="/work/$DIST"
BOOT_LOG="$LOG_DIR/rm_${MODE}_${TS}.out"
( cd /work/run; ulimit -n "$FD_LIMIT"
  export HADOOP_HOME="$H" HADOOP_CONF_DIR="$H/etc/hadoop" HADOOP_LOG_DIR="$LOG_DIR/hadoop" HADOOP_ROOT_LOGGER=INFO,console YARN_RESOURCEMANAGER_USER=root
  export YARN_RESOURCEMANAGER_OPTS="${OPTS[*]}"
  exec setsid "$H/bin/yarn" resourcemanager ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 90); do
  (exec 3<>/dev/tcp/127.0.0.1/8033) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(pgrep -f 'resourcemanager.ResourceManager' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
