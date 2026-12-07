#!/bin/bash
# 82_HBase_6 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline|aj|rm> <fd_limit>
# Apache HBase 2.3.6 standalone (master + RegionServer + ZooKeeper in one JVM, local file system) with the test coprocessor LeakObs (HBASE-26533, see fetch.sh and driver/HBaseDriver.java).
# Fresh state (data, ZooKeeper, WAL) at every boot. Master and RegionServer announce the container's network alias as host name, so the HBase client of the generator (another container
# on melt_net) can connect. Modes: baseline = stock tree; aj = BASE leg (hbase-server and hadoop-common woven with the call-site timing aspect); rm = MELT leg (woven, statically
# instrumented by rm-all.jar, plus the RM javaagent). Legs are built by scripts/rq/build_melt.py. Shipped heap policy (no -Xmx given), ActiveProcessorCount=4.
set -u
MODE="${1:?baseline|aj|rm}"
FD_LIMIT="${2:?fd_limit}"
STATE=/work/run
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=hbase-2.3.6
OPTS=()
case "$MODE" in
  baseline) ALIAS=82-HBase-6-base ;;
  aj|rm)
    [ "$MODE" = "rm" ] && { DIST="$DIST-melt"; ALIAS=82-HBase-6-MELT; } || { DIST="$DIST-aj"; ALIAS=82-HBase-6-base; }
    M="/work/$DIST/melt"
    [ -f "$M/stamp.json" ] || { echo "BOOT_FAILED: $M/stamp.json missing (run scripts/rq/build_melt.py 82_HBase_6)" >&2; exit 1; }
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

# a server of an earlier boot may still run in this container: stop it and wait until it is gone
pkill -9 -f "org.apache.hadoop.hbase.master.HMaster" >/dev/null 2>&1
for _w in $(seq 1 30); do pgrep -f "org.apache.hadoop.hbase.master.HMaster" >/dev/null 2>&1 || break; sleep 1; done
sleep 1

rm -rf "$STATE"; mkdir -p "$STATE/conf" "$STATE/logs" "$STATE/pids" "$STATE/tmp" "$LOG_DIR"
cp -r "/work/$DIST/conf/." "$STATE/conf/"
cat > "$STATE/conf/hbase-site.xml" <<XML
<?xml version="1.0"?>
<configuration>
  <property><name>hbase.rootdir</name><value>file://$STATE/hbase-data</value></property>
  <property><name>hbase.zookeeper.property.dataDir</name><value>$STATE/zk</value></property>
  <property><name>hbase.cluster.distributed</name><value>false</value></property>
  <property><name>hbase.tmp.dir</name><value>$STATE/tmp</value></property>
  <property><name>hbase.unsafe.stream.capability.enforce</name><value>false</value></property>
  <property><name>hbase.wal.provider</name><value>filesystem</value></property>
  <property><name>hbase.hfile.compaction.discharger.interval</name><value>10000</value></property>
  <property><name>hbase.coprocessor.region.classes</name><value>LeakObs</value></property>
  <property><name>hbase.master.hostname</name><value>$ALIAS</value></property>
  <property><name>hbase.regionserver.hostname</name><value>$ALIAS</value></property>
</configuration>
XML
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4"
export HBASE_CONF_DIR="$STATE/conf" HBASE_PID_DIR="$STATE/pids" HBASE_LOG_DIR="$STATE/logs" HBASE_CLASSPATH="/work/$DIST/co" HBASE_OPTS="${OPTS[*]}"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( cd "/work/$DIST" && ulimit -n "$FD_LIMIT" && exec bin/hbase-daemon.sh start master ) < /dev/null >> "$BOOT_LOG" 2>&1
BOOT_OK="no"
for i in $(seq 1 120); do
  if grep -q "Master has completed initialization" "$STATE"/logs/hbase--master-*.log 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/16010) 2>/dev/null; then BOOT_OK="yes"; break; fi
  pgrep -f "org.apache.hadoop.hbase.master.HMaster" >/dev/null 2>&1 || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; tail -20 "$STATE"/logs/hbase--master-*.log >&2; exit 1; fi
echo "PID=$(pgrep -f org.apache.hadoop.hbase.master.HMaster | head -1)"
echo "BOOT_LOG=$BOOT_LOG"
