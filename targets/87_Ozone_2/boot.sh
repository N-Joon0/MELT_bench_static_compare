#!/bin/bash
# 87_Ozone_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Ozone 0.4.1-alpha (HDDS-2487): single-node SCM + OM + datanode (as root). ContainerDataYaml.createContainerFile leaves the FileOutputStream of <id>.container open when flush()/sync() throws.
# Trigger (driver/trig_up.sh, since 2026-12-23) = `ozone scmcli create` while strace (cap SYS_PTRACE, scenario.json docker.cap_add) makes the 4th fsync of the datanode fail with EIO (the fsync of the
# .container temp file), then k=150 UpdateContainer requests for that container with every datanode fsync failing (simulated fault, judgment call of survey R20-04; driver/trig.sh = survey trigger, create only). BOOT COMPATIBILITY (survey step D): the stock jetty-util 9.3.24 cannot parse java.version 11.0.x.y (the datanode dies at start), so jetty-util-9.3.30 (base/extra via fetch.sh, sha1 92d2e21681dfb3b5e5167499618be51b25665266, Maven Central)
# replaces it in share/ozone/lib and in share/ozone/classpath/*.classpath. Shipped heap. BASELINE ONLY. State (/work/data) is wiped at every boot. Booted without ActiveProcessorCount first (rule 2026-12-08).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
O=/work/ozone-0.4.1-alpha
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
for _p in $(ps -eo pid,args | awk '/org.apache.hadoop.(ozone|hdds)/ && /[j]ava/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.hadoop.(ozone|hdds)/ && /[j]ava/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1
if [ ! -f "$O/share/ozone/lib/jetty-util-9.3.30.v20211001.jar" ]; then
  rm -f "$O/share/ozone/lib/jetty-util-9.3.24.v20180605.jar"
  cp /work/extra/jetty-util-9.3.30.v20211001.jar "$O/share/ozone/lib/"
  sed -i 's/jetty-util-9\.3\.24\.v20180605\.jar/jetty-util-9.3.30.v20211001.jar/g' "$O"/share/ozone/classpath/*.classpath
fi
rm -rf /work/data /work/conf /work/tmp /work/pids
mkdir -p /work/data /work/tmp /work/pids "$LOG_DIR/cli"
cp -r /scenario/driver/conf /work/conf
cat > /work/tmp/env.sh <<EOE
export JAVA_HOME=$JAVA_HOME
export OZONE_HOME=$O HADOOP_HOME=$O HADOOP_CONF_DIR=/work/conf HADOOP_LOG_DIR=$LOG_DIR
# ActiveProcessorCount=4 NEEDED (evidence 2026-12-10, boot without it): the datanode Ratis server fails with "failed to create a child event loop / failed to open a new selector / Too many open files" (netty event loops sized by the 512 CPUs, nofile 1024), then "ILLEGAL TRANSITION EXCEPTION -> STARTING", so the datanode never registers and SCM stays in safe mode
export JAVA_TOOL_OPTIONS=" -XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
export PATH=$O/bin:\$JAVA_HOME/bin:\$PATH
EOE
. /work/tmp/env.sh
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT"; ozone scm --init ) > "$LOG_DIR/scm_init.out" 2>&1 || { echo "BOOT_FAILED: scm --init" >&2; tail -5 "$LOG_DIR/scm_init.out" >&2; exit 1; }
( ulimit -n "$FD_LIMIT"; exec setsid ozone scm ) < /dev/null > "$LOG_DIR/scm.out" 2>&1 &
for i in $(seq 1 90); do (exec 3<>/dev/tcp/127.0.0.1/9876) 2>/dev/null && break; sleep 1; done
( ulimit -n "$FD_LIMIT"; ozone om --init ) > "$LOG_DIR/om_init.out" 2>&1 || { echo "BOOT_FAILED: om --init" >&2; tail -5 "$LOG_DIR/om_init.out" >&2; exit 1; }
( ulimit -n "$FD_LIMIT"; exec setsid ozone om ) < /dev/null > "$LOG_DIR/om.out" 2>&1 &
( ulimit -n "$FD_LIMIT"; exec setsid ozone datanode ) < /dev/null > "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/9882) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/HddsDatanodeService/ && /[j]ava/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$BOOT_LOG" >&2; tail -5 "$LOG_DIR/scm.out" >&2; exit 1; fi
echo "$SERVER_PID" > /work/pids/dn.pid
# wait until SCM has left safe mode (scmcli create needs a registered datanode)
for i in $(seq 1 90); do grep -qi "exiting safe mode\|out of safe mode\|left safe mode" "$LOG_DIR/scm.out" "$LOG_DIR/boot_${MODE}_${TS}.log" 2>/dev/null && break; sleep 2; done
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
