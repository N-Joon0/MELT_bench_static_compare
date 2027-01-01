#!/bin/bash
# 84_Flink boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Flink 1.10.1 standalone cluster on JDK 11 (FLINK-13689): JobManager and TaskManager as daemons (bin/jobmanager.sh start, bin/taskmanager.sh start), one TaskManager with one slot, conf copied from the
# shipped one (env.pid.dir, env.log.dir, io.tmp.dirs under /work, shipped heap). ONLY the TaskManager is the leaking JVM (the Elasticsearch sink of the user job opens there): its JVM options come from
# env.java.opts.taskmanager in the generated flink-conf.yaml (marker -Dmelt.node=tm and, for the legs, the woven-jar / RM options); JobManager and the CLI run from the pristine tree, the JobManager with the
# fd limit of the leg (DEP_FD_LIMIT overrides it) and without EMFILE notes. The user job jar esjob.jar (fetch.sh) is what the trigger submits; /work/run/esjob.jar links the jar of the mode so that the legs submit
# the woven copy (the TaskManager loads the user classes from the jar the client uploads). State is wiped at every boot.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
DEP_FD_LIMIT="${DEP_FD_LIMIT:-$FD_LIMIT}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
PRISTINE=/work/flink-1.10.1
DIST=job
OPTS=()
AJ_ONLY_OPTS=""
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# daemons of an earlier boot may still run in this container: stop them and wait until they are gone
for _p in $(ps -eo pid,args | awk '/org.apache.flink.runtime/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.flink.runtime/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
mkdir -p /work/run/pids /work/tmp "$LOG_DIR/flink"
C=/work/run/conf
mkdir -p $C
cp -r "$PRISTINE/conf/." $C/
{
  echo "env.pid.dir: /work/run/pids"
  echo "env.log.dir: $LOG_DIR/flink"
  echo "io.tmp.dirs: /work/tmp"
  echo "env.java.opts.taskmanager: -Dmelt.node=tm ${OPTS[*]}"
  [ -z "${AJ_ONLY_OPTS:-}" ] || { echo "env.java.opts.client: $AJ_ONLY_OPTS"; echo "env.java.opts.jobmanager: $AJ_ONLY_OPTS"; }
} >> $C/flink-conf.yaml
ln -s /work/job/esjob.jar /work/run/esjob.jar

# ActiveProcessorCount is NEEDED here: boot test 2026-12-08 without it fails at nofile 1024 on the 512-CPU host (failed to create a child event loop, Too many open files); results/boot_noapc_2026-12-08/84_Flink_base.json.
export FLINK_CONF_DIR=$C JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
( ulimit -n "$DEP_FD_LIMIT"; unset EMFILE_NOTE_FILE; cd "$PRISTINE" && exec setsid bin/jobmanager.sh start ) < /dev/null >> "$LOG_DIR/flink/jm.out" 2>&1
for i in $(seq 1 60); do (exec 3<>/dev/tcp/127.0.0.1/8081) 2>/dev/null && break; sleep 1; done
( ulimit -n "$FD_LIMIT"; cd "$PRISTINE" && exec setsid bin/taskmanager.sh start ) < /dev/null >> "$LOG_DIR/flink/tm.out" 2>&1
BOOT_OK="no"
for i in $(seq 1 120); do
  if curl -s -m 5 http://127.0.0.1:8081/taskmanagers 2>/dev/null | grep -q '"id"'; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.flink.runtime.taskexecutor.TaskManagerRunner/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$LOG_DIR/flink/tm.out" >&2; ls "$LOG_DIR/flink" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/flink/tm.out"
