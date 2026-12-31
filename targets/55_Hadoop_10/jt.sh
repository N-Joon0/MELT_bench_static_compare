#!/bin/bash
# 55_Hadoop_10: start or stop the JobTracker (dependency JVM), inside the container. Usage: jt.sh start|stop
# Used by boot.sh (first start) and trigger.sh (restart). Pristine tree, shipped heap (-Xmx1000m of bin/hadoop) and shipped conf/hadoop-env.sh, conf dir /work/run/conf
# (written by boot.sh), the fd limit of the leg (/work/run/fd_limit, never raised), no EMFILE notes. One log file per start: /logs/jt/jt_<ns>.log (DRFA),
# its path in /work/run/jt_log_path; JVM stdout/stderr appended to /logs/jt/jt.out.
set -u
ACTION="${1:?start|stop}"
jt_pids() { ps -eo pid,args | awk '/melt.node=jt/ && !/awk/ {print $1}'; }
case "$ACTION" in
  stop)
    P="$(jt_pids)"
    [ -z "$P" ] && exit 0
    kill $P 2>/dev/null
    for _w in $(seq 1 100); do [ -z "$(jt_pids)" ] && exit 0; sleep 0.1; done
    P="$(jt_pids)"; [ -n "$P" ] && kill -9 $P 2>/dev/null
    for _w in $(seq 1 50); do [ -z "$(jt_pids)" ] && exit 0; sleep 0.1; done
    echo "jt.sh: JobTracker still alive after kill -9" >&2; exit 1 ;;
  start)
    [ -n "$(jt_pids)" ] && { echo "jt.sh: JobTracker already running" >&2; exit 1; }
    FDL="$(cat /work/run/fd_limit)"
    JH="$(cat /work/run/java_home)"
    TS="$(date +%s%N)"
    echo "/logs/jt/jt_$TS.log" > /work/run/jt_log_path
    ( cd /work/run; ulimit -n "$FDL"; unset EMFILE_NOTE_FILE RM_EXTRA_OPTS
      export JAVA_HOME="$JH" JAVA_TOOL_OPTIONS="-Djava.io.tmpdir=/work/tmp" HADOOP_HOME=/work/hadoop-1.2.1 HADOOP_CONF_DIR=/work/run/conf HADOOP_LOG_DIR=/logs/jt \
             HADOOP_LOGFILE="jt_$TS.log" HADOOP_ROOT_LOGGER=INFO,DRFA HADOOP_PID_DIR=/work/run/pids HADOOP_IDENT_STRING=jt HADOOP_HOME_WARN_SUPPRESS=true \
             HADOOP_JOBTRACKER_OPTS="-Dmelt.node=jt"
      exec setsid /work/hadoop-1.2.1/bin/hadoop jobtracker ) < /dev/null >> /logs/jt/jt.out 2>&1 &
    exit 0 ;;
  *) echo "jt.sh: start|stop" >&2; exit 2 ;;
esac
