#!/bin/bash
# 31_Accumulo boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Accumulo 1.7.2 (ACCUMULO-4317): TTimeoutTransport.create(SocketAddress, long) opens a SocketChannel first and never closes it when socket.connect() throws.
# Accumulo stores tablet server host names in ZooKeeper; when the Master cannot resolve such a name, connect() of the unresolved InetSocketAddress throws
# UnknownHostException (SocketAdaptor.connect, before any connect: on JDK 11 a refused connect closes the channel itself, only the unresolved case leaks) and the
# socket fd stays open. The Master's Status Thread asks every registered tablet server for its status once per round (Master.gatherTableInformation ->
# LiveTServerSet.TServerConnection.getTableMap -> ThriftUtil.createTransport -> createClientTransport -> TTimeoutTransport.create, round = DEFAULT_WAIT_FOR_WATCHER 10 s
# or earlier on events) and after every 4th failure tries to halt the server through the transport pool (one more failed create). SocketChannelImpl has no Cleaner:
# the leaked fds stay until the Master exits. The Master is the leaking JVM.
# Setup as in the survey (R06-19), all in this container, JDK 11, every JVM at the fd limit of the leg: ZooKeeper 3.4.14 standalone (base/zookeeper-3.4.14,
# zoo_sample.cfg with its own dataDir), Hadoop 2.10.2 only as client jars (base/hadoop-2.10.2, no HDFS daemon: instance.volumes=file:///work/run/acc-vol, the survey's
# choice), accumulo init, the Master, one "home" tablet server under the container host name (hosts the root tablet and the metadata tablets the balancer leaves on it), and NT more tablet servers
# started with -a ts1.local .. tsNT.local (alias lines "127.0.0.1 tsK.local" that this script writes into the CONTAINER's /etc/hosts; the host's /etc/hosts is never
# touched). No gc, monitor or tracer process (not needed for the leak; the survey ran none either).
# The issue's condition (unresolvable tablet server names in ZooKeeper; the reporter's workaround was to add them to /etc/hosts) is created by prepare.sh: it removes the
# tsK.local lines from the container's /etc/hosts, so that after the Master's JVM DNS cache (30 s) every status call to tsK fails with UnknownHostException. Editing the
# container's /etc/hosts is therefore part of the scenario (= the issue's condition). The NT tablet servers keep running and keep their ZooKeeper locks (except a tsK to which the Master still holds a pooled connection: its halt gets through and it exits).
# Second leak path seen in the probe: the balancer places one metadata tablet on a tsK while the names still resolve; once that tsK is halted, the Master's
# "Metadata Tablets" watcher re-assigns the tablet to another unresolvable tsK and retries about once per second (LiveTServerSet.assignTablet -> TTimeoutTransport.create,
# the reporter's own stack trace in the issue), one leaked fd per retry.
# SCENARIO DESIGN CHOICE: NT=10 unresolvable tablet servers (the survey had 5): each goes through the same leak line once per status round (10 s), plus a failed halt
# every 4th round. Two regimes per boot (where the Master re-assigns the halted tsK's metadata tablet: home = no retry loop, another tsK = retry about 1 per s):
# manual probe 2026-12-27 (retry running): about 1.8-2 leaked fds per s, Master 170 -> 1024 fds 436 s after the aliases were removed; tuned_leak smoke_full 2026-12-27
# (33 retry lines only): 1.29 fds per s, EMFILE (JDK note) at 644.8 s = 73 triggers started. Status rounds alone with NT=1: about 2 h to 1024.
# Only the Master gets EMFILE notes (EMFILE_NOTE_FILE unset for every other JVM) and writes its logs at the top level of /logs (master_<host>.log / .debug.log, read by
# tuned_leak.py --log-emfile); tablet servers log to /logs/acc/<name>, init to /logs/acc, ZooKeeper to /logs/zk. Old top-level logs move to /logs/old/<ts>/ per boot.
# Fresh state (ZooKeeper data, Accumulo volume, accumulo init) at every boot.
# Deviations from the shipped defaults, with reasons:
#  - Accumulo conf = the shipped example conf/examples/1GB/standalone (non-native maps), copied to /work/run/acconf; heaps and GC flags as shipped in its accumulo-env.sh
#    (master -Xmx128m -Xms128m, tserver -Xmx384m -Xms384m, CMS flags of ACCUMULO_GENERAL_OPTS). Not the 512MB example of the survey: its tserver -Xmx128m fails the
#    TabletServerResourceManager check ("Maximum tablet server map memory ... is too large") and the survey had to raise it to 512m; the 1GB example passes with its own heap.
#  - accumulo-site.xml (conf_site.py): instance.volumes=file:///work/run/acc-vol (empty in the example; survey: local file volume, no HDFS). The tsK.local tablet servers get
#    own conf dirs (/work/run/acconf_tsK) that differ only in tserver.port.client=9810+K and replication.receipt.service.port=10100+K (several tablet servers in one
#    container, as the survey's conf_tsK; tserver.port.search does not cover the replication port). Everything else as in the example.
#  - Hadoop 2.10.2 ships no log4j*.jar (only reload4j) and bin/accumulo stops without one: CLASSPATH= the reload4j jar of Hadoop (survey).
#  - JAVA_HOME, HADOOP_PREFIX, ZOOKEEPER_HOME exported (the example's accumulo-env.sh has /path/to placeholders and keeps exported values).
#  - No -XX:ActiveProcessorCount: every JVM (ZooKeeper, Master, 11 tablet servers) boots at nofile 1024 on the 512-CPU host without it (boot test 2026-12-27: Master 170 fds,
#    tablet servers 165-177, ZooKeeper 31). The survey's APC=4 and -Xmx512m are not used.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
NT=10                         # unresolvable tablet servers ts1.local .. tsNT.local (design choice, see header)
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
ZK=/work/zookeeper-3.4.14
HADOOP=/work/hadoop-2.10.2
ACC_P=/work/accumulo-1.7.2
DIST=accumulo-1.7.2
ACC_PW=secret                 # root password of the throw-away instance (= trace.token.property.password of the shipped example)
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# processes of an earlier boot may still run in this container: stop all and wait until they are gone
PAT='/(org.apache.accumulo.start.Main|org.apache.zookeeper.server)/ && /java/ && !/awk/'
for _p in $(ps -eo pid,args | awk "$PAT {print \$1}"); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk "$PAT {print \$1}")" ] && break; sleep 1; done
sleep 1

rm -rf /work/run /work/tmp
TS="$(date +%s)"
mkdir -p /work/run/acconf /work/run/data/zk /work/tmp "$LOG_DIR/zk" "$LOG_DIR/acc" "$LOG_DIR/old/$TS"
# tuned_leak.py --log-emfile reads every top-level /logs/*.log from offset 0: logs of an earlier boot must not be there (boot.log / prepare.log belong to the harness)
for f in "$LOG_DIR"/*.log; do
  case "$(basename "$f")" in boot.log|prepare.log|agent.log|'*.log') ;; *) mv "$f" "$LOG_DIR/old/$TS/" ;; esac
done
for d in zk acc; do [ -z "$(ls -A "$LOG_DIR/$d")" ] || { mkdir -p "$LOG_DIR/old/$TS/$d"; mv "$LOG_DIR/$d"/* "$LOG_DIR/old/$TS/$d/"; }; done
rmdir "$LOG_DIR/old/$TS" 2>/dev/null
echo "$NT" > /work/run/nt

# ---- container /etc/hosts: alias lines for ts1.local .. tsNT.local (bind mount of docker: rewrite in place, never mv); prepare.sh removes them again
grep -Ev '[[:space:]]ts[0-9]+\.local$' /etc/hosts > /work/run/hosts.nolocal
cp /work/run/hosts.nolocal /work/run/hosts.with
for k in $(seq 1 "$NT"); do echo "127.0.0.1 ts$k.local" >> /work/run/hosts.with; done
cat /work/run/hosts.with > /etc/hosts

# ---- ZooKeeper 3.4.14 (zoo_sample.cfg, own dataDir)
sed 's#^dataDir=.*#dataDir=/work/run/data/zk#' "$ZK/conf/zoo_sample.cfg" > /work/run/zoo.cfg
( ulimit -n "$FD_LIMIT"; unset EMFILE_NOTE_FILE; export ZOO_LOG_DIR="$LOG_DIR/zk"; cd /work/run
  exec setsid "$ZK/bin/zkServer.sh" start-foreground /work/run/zoo.cfg ) < /dev/null > "$LOG_DIR/zk/zk.out" 2>&1 &
for i in $(seq 1 60); do [ "$( (exec 3<>/dev/tcp/127.0.0.1/2181; echo ruok >&3; timeout 2 cat <&3) 2>/dev/null)" = "imok" ] && break; sleep 1; done

# ---- Accumulo 1.7.2 (shipped example conf 1GB/standalone)
cp "$ACC_P"/conf/examples/1GB/standalone/* /work/run/acconf/
python3 -I /scenario/conf_site.py "$ACC_P/conf/examples/1GB/standalone/accumulo-site.xml" /work/run/acconf/accumulo-site.xml \
  instance.volumes=file:///work/run/acc-vol || { echo "BOOT_FAILED: accumulo-site.xml" >&2; exit 1; }
[ ${#OPTS[@]} -eq 0 ] || echo 'ACCUMULO_MASTER_OPTS="${ACCUMULO_MASTER_OPTS} ${MELT_MASTER_EXTRA:-}"' >> /work/run/acconf/accumulo-env.sh
export HADOOP_PREFIX="$HADOOP" ZOOKEEPER_HOME="$ZK" ACCUMULO_CONF_DIR=/work/run/acconf
export CLASSPATH="$(ls "$HADOOP"/share/hadoop/common/lib/reload4j-*.jar | head -1)"
( unset EMFILE_NOTE_FILE; export ACCUMULO_HOME="$ACC_P" ACCUMULO_LOG_DIR="$LOG_DIR/acc"; ulimit -n "$FD_LIMIT"
  "$ACC_P/bin/accumulo" init --instance-name test --password "$ACC_PW" ) < /dev/null > "$LOG_DIR/acc/init.out" 2>&1 || { echo "BOOT_FAILED: accumulo init" >&2; tail -8 "$LOG_DIR/acc/init.out" >&2; exit 1; }
# the leaking JVM: Master from the tree of the mode, logs at the top level of /logs, EMFILE notes on
( export ACCUMULO_HOME="/work/$DIST" ACCUMULO_LOG_DIR="$LOG_DIR" MELT_MASTER_EXTRA="${OPTS[*]}"; ulimit -n "$FD_LIMIT"
  exec setsid "/work/$DIST/bin/accumulo" master ) < /dev/null > "$LOG_DIR/acc/master.out" 2>&1 &
# home tablet server (container host name, hosts the root and metadata tablets)
mkdir -p "$LOG_DIR/acc/home"
( unset EMFILE_NOTE_FILE; export ACCUMULO_HOME="$ACC_P" ACCUMULO_LOG_DIR="$LOG_DIR/acc/home"; ulimit -n "$FD_LIMIT"
  exec setsid "$ACC_P/bin/accumulo" tserver ) < /dev/null > "$LOG_DIR/acc/home/tserver.out" 2>&1 &
# wait until the home tablet server is registered, then start the NT tsK.local tablet servers
MLOG="$LOG_DIR/master_$(hostname).debug.log"
for i in $(seq 1 120); do grep -q "There are now 1 tablet servers" "$MLOG" 2>/dev/null && break; sleep 1; done
for k in $(seq 1 "$NT"); do
  mkdir -p "$LOG_DIR/acc/ts$k"
  # own conf dir per tablet server: own client and replication ports (9810+K, 10100+K), as the survey's conf_tsK
  cp -r /work/run/acconf "/work/run/acconf_ts$k"
  python3 -I /scenario/conf_site.py /work/run/acconf/accumulo-site.xml "/work/run/acconf_ts$k/accumulo-site.xml" \
    "tserver.port.client=$((9810 + k))" "replication.receipt.service.port=$((10100 + k))" || { echo "BOOT_FAILED: conf of ts$k" >&2; exit 1; }
  ( unset EMFILE_NOTE_FILE; export ACCUMULO_HOME="$ACC_P" ACCUMULO_LOG_DIR="$LOG_DIR/acc/ts$k" ACCUMULO_CONF_DIR="/work/run/acconf_ts$k"; ulimit -n "$FD_LIMIT"
    exec setsid "$ACC_P/bin/accumulo" tserver -a "ts$k.local" ) < /dev/null > "$LOG_DIR/acc/ts$k/tserver.out" 2>&1 &
done
BOOT_OK="no"
for i in $(seq 1 180); do
  (exec 3<>/dev/tcp/127.0.0.1/9999) 2>/dev/null && grep -q "There are now $((NT + 1)) tablet servers" "$MLOG" 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
sleep 5    # a tablet server that cannot start its replication service registers first and dies a moment later: count the live ones after a short wait
NTS="$(ps -eo pid,args | awk '/org.apache.accumulo.start.Main tserver/ && /java/ && !/awk/' | wc -l)"
[ "$NTS" -eq $((NT + 1)) ] || { echo "BOOT_FAILED: $NTS of $((NT + 1)) tablet servers running" >&2; BOOT_OK="no"; }
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.accumulo.start.Main master/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then
  echo "BOOT_FAILED (master pid '${SERVER_PID}', tablet servers: $(grep -o 'There are now [0-9]* tablet servers' "$MLOG" 2>/dev/null | tail -1))" >&2
  tail -5 "$LOG_DIR"/acc/master.out "$LOG_DIR"/master_*.log >&2; exit 1
fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR"
