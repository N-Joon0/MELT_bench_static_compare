#!/bin/bash
# 55_Hadoop_10 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Hadoop 1.2.1 MapReduce (HADOOP-7146, lead R11-16): ipc.Server opens one Selector in Listener (closed when the listener ends), one read Selector per Reader
# (Server.java L348) and one write Selector in Responder (L632). Server.stop() wakes the listener and interrupts the responder, but nothing ever closes the read
# and write selectors (the Reader runnables also stay blocked in select(): readPool.shutdown() neither wakes nor interrupts them). Each stop of an IPC server
# therefore leaks 2 selectors = 6 fds (epoll fd + wakeup pipe pair each, JDK 11 EPollSelectorImpl). EPollSelectorImpl has no Cleaner and the Reader thread keeps
# its selector strongly reachable: GC never reclaims them.
# Leak path in this setup: the TaskTracker (the leaking JVM) stops and re-creates its own RPC server (taskReportServer) in-process whenever the JobTracker answers
# a heartbeat with ReinitTrackerAction ("Recieved ReinitTrackerAction from JobTracker", "Reinitializing local state": TaskTracker.run() -> close() -> L1491
# taskReportServer.stop(), then initialize() -> RPC.getServer). A restarted JobTracker does not know the running TaskTracker, so every JobTracker restart = one
# TaskTracker reinit = one leaked IPC server. trigger.sh = one JobTracker restart (jt.sh) + wait for the reinit and the re-registration.
# Setup (as the survey R11-16): JobTracker and TaskTracker as two separate JVMs in this container (bin/hadoop jobtracker / bin/hadoop tasktracker, own conf dir
# /work/run/conf = shipped conf + core-site fs.default.name file:/// + mapred-site mapred.job.tracker localhost:9001, local/system dirs under /work/run/data,
# http on 127.0.0.1:50030 / 127.0.0.1:50060). No HDFS (local file system). The TaskTracker alone gets the leg of the mode and the marker -Dmelt.node=tt
# (process_match); the JobTracker is a dependency JVM (pristine tree, marker -Dmelt.node=jt, started by /scenario/jt.sh here and by every trigger) and runs with
# the SAME fd limit as the TaskTracker (written to /work/run/fd_limit for jt.sh), without EMFILE notes (EMFILE_NOTE_FILE unset).
# Deviations from shipped defaults: none for the JVMs (bin/hadoop JAVA_HEAP_MAX -Xmx1000m for both, shipped GC, shipped conf/hadoop-env.sh incl. the
# JobTracker's -Dcom.sun.management.jmxremote; the survey's step E TaskTracker heap -Xms16g/-Xmx16g/-Xmn12g is NOT used). NO -XX:ActiveProcessorCount: the survey
# set it (JAVA_TOOL_OPTIONS) without a failing boot; the boot test on 2026-12-27 without it at nofile 1024 on the 512-CPU host is fine (see the smoke report:
# TaskTracker idles at 75 fds, JobTracker at 73). Logging: HADOOP_ROOT_LOGGER=INFO,DRFA (the daemon logger of bin/hadoop-daemon.sh) into a log
# file per boot (TaskTracker: /logs/tt_<mode>_<ts>.log, its path in /work/run/tt_log_path, so `tuned_leak.py --log-emfile` sees only this boot;
# JobTracker: /logs/jt/jt_<ts>.log, a sub folder that --log-emfile does not read). JVM stdout/stderr go to /logs/tt.out and /logs/jt/jt.out.
# State (/work/run, /work/tmp) is wiped at every boot; JVMs of an earlier boot are stopped first.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
# (targets.json spec.rm_options; pass it through RM_EXTRA_OPTS).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
PRISTINE=/work/hadoop-1.2.1
DIST=hadoop-1.2.1
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# JVMs of an earlier boot may still run in this container: stop all and wait until they are gone
for _p in $(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/melt.node=/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run/conf /work/run/data /work/run/pids /work/tmp "$LOG_DIR/jt"
cp "$PRISTINE"/conf/* /work/run/conf/
cat > /work/run/conf/core-site.xml <<'EOC'
<?xml version="1.0"?>
<configuration>
  <property><name>fs.default.name</name><value>file:///</value></property>
  <property><name>hadoop.tmp.dir</name><value>/work/run/data/tmp</value></property>
</configuration>
EOC
cat > /work/run/conf/mapred-site.xml <<'EOC'
<?xml version="1.0"?>
<configuration>
  <property><name>mapred.job.tracker</name><value>localhost:9001</value></property>
  <property><name>mapred.local.dir</name><value>/work/run/data/mapred/local</value></property>
  <property><name>mapred.system.dir</name><value>/work/run/data/mapred/system</value></property>
  <property><name>mapred.job.tracker.http.address</name><value>127.0.0.1:50030</value></property>
  <property><name>mapred.task.tracker.http.address</name><value>127.0.0.1:50060</value></property>
</configuration>
EOC
echo "$FD_LIMIT" > /work/run/fd_limit
echo "$JAVA_HOME" > /work/run/java_home
export JAVA_TOOL_OPTIONS="-Djava.io.tmpdir=/work/tmp"

# JobTracker (dependency): same script as the triggers use
bash /scenario/jt.sh start || { echo "BOOT_FAILED: jobtracker" >&2; exit 1; }
for i in $(seq 1 90); do (exec 3<>/dev/tcp/127.0.0.1/9001) 2>/dev/null && break; sleep 1; done
JTLOG="$(cat /work/run/jt_log_path)"

# TaskTracker (leaking JVM): leg of the mode, fd limit of the leg, EMFILE notes on
TS="$(date +%s)"
TTLOG="tt_${MODE}_${TS}.log"
echo "$LOG_DIR/$TTLOG" > /work/run/tt_log_path
( cd /work/run; ulimit -n "$FD_LIMIT"
  export HADOOP_HOME="/work/$DIST" HADOOP_CONF_DIR=/work/run/conf HADOOP_LOG_DIR="$LOG_DIR" HADOOP_LOGFILE="$TTLOG" HADOOP_ROOT_LOGGER=INFO,DRFA \
         HADOOP_PID_DIR=/work/run/pids HADOOP_IDENT_STRING=tt HADOOP_HOME_WARN_SUPPRESS=true
  export HADOOP_TASKTRACKER_OPTS="-Dmelt.node=tt ${OPTS[*]:-}"
  exec setsid "/work/$DIST/bin/hadoop" tasktracker ) < /dev/null >> "$LOG_DIR/tt.out" 2>&1 &

# ready = TaskTracker http up AND registered with the JobTracker (a trigger before the registration would not get a reinit)
BOOT_OK="no"
for i in $(seq 1 120); do
  (exec 3<>/dev/tcp/127.0.0.1/50060) 2>/dev/null && grep -q "Adding tracker tracker_" "$JTLOG" 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/melt.node=tt/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$LOG_DIR/$TTLOG" "$LOG_DIR/tt.out" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/$TTLOG"
