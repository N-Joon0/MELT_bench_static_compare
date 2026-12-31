#!/bin/bash
# 41_ZooKeeper boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache ZooKeeper 3.4.14 quorum peer (ZOOKEEPER-2442): QuorumCnxManager.connectOne(long sid) creates a java.net.Socket (L556), sets options and connects to the
# peer's election address (L558); the catch blocks for UnresolvedAddressException and IOException (L570-593) log "Cannot open channel to <sid> at election address
# <addr>" and never close the socket. On JDK 17 (NioSocketImpl) a connect to an unresolved InetSocketAddress throws UnknownHostException after the socket fd was
# created, so every failed attempt leaks one unconnected socket fd (in no /proc/net table). The peer stays LOOKING: FastLeaderElection.lookForLeader sends
# notifications to every voting peer each round and doubles its wait from finalizeWait 200 ms up to maxNotificationInterval 60 s (both hard-coded final static in
# 3.4.14 FastLeaderElection.java L62/L71, no config knob), so after a ramp of about 10 rounds in about 100 s there is one round per 60 s, and every round calls
# connectOne once per unresolvable peer (periodic leak, no client call reaches it). java.net.Socket has a Cleaner, so a young GC that finds the sockets unreachable
# closes them (survey: forced GC 63 -> 22 fds). Shipped heap = none in zkServer.sh = JDK default (G1; on this host 2 GB committed at start, eden 112 MB, 96 MB
# after the first young GC), and every leak event allocates (WARN + stack trace of the UnknownHostException, recreateSocketAddresses lookup + its WARN + trace):
# about 16 MB of eden per 180-200 events, so the young GC is in a race with the leak (see the smokes below).
# Setup (survey R08-05): one peer (myid 1, server.1=localhost:2888:3888) of a config whose other voting peers have unresolvable names (nohost<k>.invalid:2888:3888;
# ".invalid" is reserved by RFC 2606 and never resolves; resolver answer in the container about 6 ms). zoo.cfg = conf/zoo_sample.cfg of the dist (tickTime 2000,
# initLimit 10, syncLimit 5, clientPort 2181) with dataDir=/work/run/data and the server.N lines; log4j.properties = the dist's, unchanged.
# SCENARIO DESIGN CHOICE (approved by the user 2026-12-28, MELT_bench docs/S16 #7): NP unresolvable peers. NP=2 is the survey's condition: 2 leak events per 60 s round, about 1.0 fd each (survey: 20
# events +20 fds), i.e. about 2 fds/min after the ramp: (1024 - ~45 boot - ~20 ramp) / 2 per min = about 480 min, about 8 h to EMFILE per run (over the 3 h cap of
# the track); eden use is driven by the events (about 990 events per 64 MB at NP=30 and 960 at NP=60), so NP=2 would most likely also reach EMFILE in GC
# cycle 2, only after about 8 h: the reason for NP>2 is the time cap, not the GC. NP>2 keeps every timing setting shipped (back-off
# untouched) and only lists more unreachable voting peers (the issue's own condition, more of it): NP fds per round. Set NP below (env ZK_NP overrides;
# triggers.json events_per_trigger must equal NP).
# Boot test 2026-12-27 (no APC): boots at nofile 1024, 31 threads, idle 19 fds (13 files, 3 LISTEN 2181/3888/JMX, 1 unix, eventpoll, eventfd); the ramp leaks NP x 10 in the
# first 100 s (the orchestrator's boot fd count is taken mid-ramp). Every leaked fd = 1 unconnected socket (sock_attr "not_in_table"), +1.00 fd per event.
# Direct boots 2026-12-27 (orchestrator boot --no-index, no harness trigger, fds/jstat by docker exec every 30 s):
#   NP=30: young GC #1 about 15 min after boot at 679 fds (660 leaked) -> 47 fds; cycle 2 reached EMFILE ("Too many open files" at Socket.createImpl from
#          QuorumCnxManager.setSockOpts in connectOne L557) 47.8 min after boot, eden 64 of 96 MB used.
#   NP=60: young GC #1 about 7 min after boot at 859-919 fds -> 66; cycle 2 reached EMFILE 22.7 min after boot, eden 64 of 96 MB used.
# Smoke 2026-12-27 (tuned_leak --sessions 1 --log-emfile, NP=60, RM 9e6daca not loaded): young GC #1 at 335-340 s (fd 799 -> 43), JDK EMFILE note at
#   about 1362 s after boot ready, 26 triggers started before it (+1 warmup), 74 notes; every trigger ok (60 s rounds).
# Launch = shipped launcher bin/zkServer.sh start-foreground (exec java, so the backgrounded setsid PID is the JVM) with JAVA_HOME = the bench JDK, ZOOCFGDIR =
# /work/run/conf, ZOO_LOG_DIR=/logs, ZOO_LOG4J_PROP unset (shipped INFO,CONSOLE): the console goes to /logs/zookeeper_<mode>_<ts>.log (no ROLLINGFILE roll),
# older zookeeper_*.log files are moved to /logs/old/ at every boot (tuned_leak --log-emfile reads every top-level /logs/*.log from offset 0).
# Shipped launcher defaults kept: no heap flags (JDK default heap and GC = G1), local JMX (-Dcom.sun.management.jmxremote, no port). JVMFLAGS unset.
# Bench convention: JAVA_TOOL_OPTIONS=-Djava.io.tmpdir=/work/tmp. No ActiveProcessorCount (not needed, boot test above).
# The survey's step E heap (-Xms16g -Xmx16g -Xmn12g) and its JAVA_TOOL_OPTIONS=-XX:ActiveProcessorCount=4 are NOT used.
# State: /work/run (config, data dir with myid 1) and /work/tmp are wiped at every boot; the previous peer is stopped.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
NP="${ZK_NP:-60}"                        # unresolvable voting peers (scenario design knob; 2 = survey condition, about 8 h to 1024); env ZK_NP overrides
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-17-openjdk-amd64}"
DIST=zookeeper-3.4.14
PAT='org.apache.zookeeper.server.quorum.QuorumPeerMain'
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk -v p="$PAT" 'index($0, p) && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk -v p="$PAT" 'index($0, p) && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

ZH="/work/$DIST"
[ -f "$ZH/zookeeper-3.4.14.jar" ] || { echo "BOOT_FAILED: $ZH missing (python3 sc.py fetch 41)" >&2; exit 1; }
rm -rf /work/run /work/tmp
mkdir -p /work/run/conf /work/run/data /work/tmp "$LOG_DIR"
mkdir -p "$LOG_DIR/old"
for f in "$LOG_DIR"/zookeeper_*.log; do [ -f "$f" ] && mv "$f" "$LOG_DIR/old/"; done
echo 1 > /work/run/data/myid
cp "$ZH/conf/log4j.properties" "$ZH/conf/configuration.xsl" /work/run/conf/
{ sed 's#^dataDir=.*#dataDir=/work/run/data#' "$ZH/conf/zoo_sample.cfg"
  echo "server.1=localhost:2888:3888"
  for k in $(seq 1 $NP); do echo "server.$((k + 1))=nohost$k.invalid:2888:3888"; done
} > /work/run/conf/zoo.cfg
echo "$NP" > /work/run/np
export ZOOCFGDIR=/work/run/conf ZOO_LOG_DIR="$LOG_DIR"
unset ZOO_LOG4J_PROP JVMFLAGS
export SERVER_JVMFLAGS="${OPTS[*]:-}"
export JAVA_TOOL_OPTIONS="-Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/zookeeper_${MODE}_${TS}.log"
echo "$BOOT_LOG" > /work/run/zk_log_path
( cd "$ZH"; ulimit -n "$FD_LIMIT"
  exec setsid bash "$ZH/bin/zkServer.sh" start-foreground ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 90); do
  (exec 3<>/dev/tcp/127.0.0.1/2181) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk -v p="$PAT" 'index($0, p) && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
