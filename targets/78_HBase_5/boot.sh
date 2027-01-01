#!/bin/bash
# 78_HBase_5 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache HBase 2.6.0 (HBASE-28669): when a RegionServer dies, a live RegionServer claims its replication queue and runs it as a RecoveredReplicationSource; the source starts its
# ReplicationEndpoint (HBaseInterClusterReplicationEndpoint.doStart -> HBaseReplicationEndpoint.reloadZkWatcher creates a ZKWatcher = a ZooKeeper client to the PEER cluster).
# When the recovered queue is done, RecoveredReplicationSource.tryFinish removes the source ("Finished recovering queue" log line) but never stops the endpoint, so the ZooKeeper
# client (socket to the peer ZooKeeper port 2182 + its NIO selector: eventpoll + pipe fds + a SendThread/EventThread pair) stays open for the life of the JVM. Fixed in 2.6.1 / 2.5.11
# (commit 73651dcd85: tryFinish calls getReplicationEndpoint().stop()).
# Setup as in the survey (R16-06), one container, local file:// root dirs:
#   cluster A, pseudo-distributed: HBase's own ZooKeeper (localhost:2181, hbase zookeeper), Master (16000/16010), RegionServer rs1 (16020/16030, conf /work/confA, ident meltrs1) and
#   RegionServer rs2 (16022/16032, conf /work/confA2, ident meltrs2). rs2 is the LEAKING JVM (it claims rs1's queue at every trigger); zk, master and rs1 are dependencies.
#   cluster B (peer), standalone (master + RegionServer + ZooKeeper in one JVM): zk 2182, ports 17000/17010/17020/17030, conf /work/confB, ident meltB.
#   prepare.sh creates t1 (REPLICATION_SCOPE 1) on both clusters, add_peer 1 = localhost:2182:/hbase on A and puts one row.
#   Trigger (trigger.sh, exec in this container): graceful stop (kill TERM) of rs1, wait for rs2's next "Finished recovering queue" line, restart rs1 (same settings as here).
# Every JVM gets the fd limit of the leg (nofile 1024) and -XX:ActiveProcessorCount=4 (see the evidence at JAVA_TOOL_OPTIONS below); only rs2 writes EMFILE notes (EMFILE_NOTE_FILE unset for the others). All server logs are written directly into /logs
# (hbase-<ident>-<daemon>-<host>.log); the logs of the previous boot are moved to /logs/prev_boot/ first. Do NOT use tuned_leak.py --log-emfile for this target: every HBase JVM
# logs its environment at start-up (util.ServerCommandLine: env:EMFILE_NOTE_FILE=...), which matches the EMFILE regex at once (smoke 2026-12-27 stopped after 1 trigger). Rely on
# the patched-JDK note of rs2 (covers the leak path's SocketChannel / Selector (epoll + pipe) opens and the WAL FileInputStream).
# Deviations from the shipped defaults (all from the survey): hbase.cluster.distributed=true on A (two RegionServers need it); file:// root dirs with hbase.wal.provider=filesystem and
# hbase.unsafe.stream.capability.enforce=false (local file system has no hflush/hsync capability); hbase.master.hostname / hbase.regionserver.hostname=localhost; own ports for rs2 and
# cluster B. NOT taken from the survey: replication.sleep.before.failover=2000 on rs2 (a cadence setting, survey only): the shipped default 30000 ms stays, so rs2 waits 30-60 s before
# it claims a queue. Shipped heap and GC (bin/hbase default HBASE_OPTS -XX:+UseG1GC, no -Xmx; the survey's step-E heap was for the GC check only). State is wiped at every boot.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=hbase-2.6.0-hadoop3
HB=/work/$DIST
LEG=$DIST
MELT_FLAGS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# processes of an earlier boot may still run in this container: stop all and wait until they are gone
for _p in $(ps -eo pid,args | awk '/org.apache.hadoop.hbase/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.hadoop.hbase/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/confA /work/confA2 /work/confB /work/dataA /work/dataB /work/run /work/tmp "$LOG_DIR/prev_boot"
mkdir -p /work/confA /work/confA2 /work/confB /work/dataA /work/dataB /work/run/pids /work/tmp "$LOG_DIR/prev_boot"
# logs of the previous boot out of the --log-emfile scan (it reads only *.log directly in /logs)
for _f in "$LOG_DIR"/hbase-* "$LOG_DIR"/SecurityAuth.audit*; do [ -e "$_f" ] && mv "$_f" "$LOG_DIR/prev_boot/"; done
mkconf() { # dir distributed zkport dataX master minfo rs rinfo
  local C=/work/$1 D=/work/$4
  cp "$HB/conf/log4j2.properties" "$HB/conf/log4j2-hbtop.properties" "$C/"
  cat > "$C/hbase-site.xml" <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>hbase.cluster.distributed</name><value>$2</value></property>
  <property><name>hbase.rootdir</name><value>file://$D/hbase</value></property>
  <property><name>hbase.tmp.dir</name><value>$D/tmp</value></property>
  <property><name>hbase.zookeeper.property.dataDir</name><value>$D/zk</value></property>
  <property><name>hbase.zookeeper.property.clientPort</name><value>$3</value></property>
  <property><name>hbase.zookeeper.quorum</name><value>localhost</value></property>
  <property><name>hbase.wal.provider</name><value>filesystem</value></property>
  <property><name>hbase.unsafe.stream.capability.enforce</name><value>false</value></property>
  <property><name>hbase.master.hostname</name><value>localhost</value></property>
  <property><name>hbase.regionserver.hostname</name><value>localhost</value></property>
  <property><name>hbase.master.port</name><value>$5</value></property>
  <property><name>hbase.master.info.port</name><value>$6</value></property>
  <property><name>hbase.regionserver.port</name><value>$7</value></property>
  <property><name>hbase.regionserver.info.port</name><value>$8</value></property>
</configuration>
EOC
  cat > "$C/hbase-env.sh" <<EOC
export JAVA_HOME=$JAVA_HOME
export HBASE_MANAGES_ZK=false
export HBASE_PID_DIR=/work/run/pids
export HBASE_LOG_DIR=$LOG_DIR
EOC
}
mkconf confA  true  2181 dataA 16000 16010 16020 16030
mkconf confA2 true  2181 dataA 16000 16010 16022 16032
mkconf confB  false 2182 dataB 17000 17010 17020 17030
# ActiveProcessorCount is NEEDED here: boot test 2026-12-27 without it at nofile 1024 on the 512-CPU host failed in master, rs1, rs2 and cluster B ("Failed construction RegionServer",
# Caused by: org.apache.hbase.thirdparty.io.netty.channel.ChannelException: epoll_create1() failed: Too many open files; netty event loop groups sized by the CPU count), as in 1/38/44.
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
export HBASE_HOME="$HB"
# settings trigger.sh needs to restart rs1 exactly as here
cat > /work/run/rs1.env <<EOC
FD_LIMIT=$FD_LIMIT
JAVA_HOME=$JAVA_HOME
JAVA_TOOL_OPTIONS="$JAVA_TOOL_OPTIONS"
HB=$HB
EOC
( ulimit -n "$FD_LIMIT"; unset EMFILE_NOTE_FILE; export HBASE_CONF_DIR=/work/confA HBASE_IDENT_STRING=meltzk; setsid "$HB/bin/hbase-daemon.sh" start zookeeper )
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/2181) 2>/dev/null && break; sleep 1; done
( ulimit -n "$FD_LIMIT"; unset EMFILE_NOTE_FILE; export HBASE_CONF_DIR=/work/confA HBASE_IDENT_STRING=meltmaster; setsid "$HB/bin/hbase-daemon.sh" start master )
( ulimit -n "$FD_LIMIT"; unset EMFILE_NOTE_FILE; export HBASE_CONF_DIR=/work/confB HBASE_IDENT_STRING=meltB; setsid "$HB/bin/hbase-daemon.sh" start master )
for i in $(seq 1 90); do (exec 3<>/dev/tcp/127.0.0.1/16010) 2>/dev/null && break; sleep 1; done
( ulimit -n "$FD_LIMIT"; unset EMFILE_NOTE_FILE; export HBASE_CONF_DIR=/work/confA HBASE_IDENT_STRING=meltrs1; setsid "$HB/bin/hbase-daemon.sh" start regionserver )
# rs2 = the leaking JVM: leg tree and flags, keeps EMFILE_NOTE_FILE
( ulimit -n "$FD_LIMIT"; export HBASE_CONF_DIR=/work/confA2 HBASE_IDENT_STRING=meltrs2; [ "$MODE" = "baseline" ] || export HBASE_HOME="/work/$LEG" HBASE_REGIONSERVER_OPTS="${MELT_FLAGS[*]}"
  setsid "/work/$LEG/bin/hbase-daemon.sh" start regionserver )
BOOT_OK="no"
for i in $(seq 1 240); do
  if (exec 3<>/dev/tcp/127.0.0.1/16030) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/16032) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/17030) 2>/dev/null \
     && grep -q "Master has completed initialization" "$LOG_DIR"/hbase-meltmaster-master-*.log 2>/dev/null && grep -q "Master has completed initialization" "$LOG_DIR"/hbase-meltB-master-*.log 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/hbase.id.str=meltrs2 / && /HRegionServer/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; ls "$LOG_DIR" >&2; tail -n 8 "$LOG_DIR"/hbase-meltrs2-regionserver-*.out "$LOG_DIR"/hbase-meltmaster-master-*.out >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR"
