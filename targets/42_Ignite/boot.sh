#!/bin/bash
# 42_Ignite boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Ignite 2.6.0 server node (IGNITE-9657): TcpDiscoverySpi.openSocket(InetSocketAddress, helper) calls openSocket(createSocket(), ...); createSocket() creates and
# binds a java.net.Socket (TcpDiscoverySpi.java L1469-1471) and openSocket(Socket, ...) resolves the host (L1444 InetAddress.getByName) and connects with no try/catch, so
# when the host of an ipFinder address cannot be resolved the UnknownHostException leaves the bound socket open; the caller (ServerImpl.sendMessageDirectly) never got
# the reference. The join loop of a server node with a static (non-shared) ipFinder that lists no reachable peer and no local address retries forever, every
# reconnectDelay (2 s, default; joinTimeout 0 = no limit), and every round leaks the sockets of the attempts on the unresolvable address (periodic leak, no client call).
# The leaked sockets are unconnected (bound only): they appear in no /proc/net table. java.net.Socket has a Cleaner on JDK 11 (SocketCleanable), so a GC that finds the
# sockets unreachable closes them: whether the shipped 1 GiB heap collects them before 1024 is the open question of this target (survey: reclaimed by a forced GC).
# Setup (survey R08-12, cfg_bad.xml): node config /work/run/ignite-unresolved.xml = IgniteConfiguration with TcpDiscoverySpi + TcpDiscoveryVmIpFinder listing only
# NH unresolvable host names (nohost<k>.invalid:47500; ".invalid" is reserved by RFC 2606 and never resolves). NH=1 = the survey's (and the issue's) condition.
# Boot necessity: bin/ignite.sh of 2.6.0 refuses JDK 11 (functions.sh checkJava accepts only "1.8.*|9.*": "The version of JAVA installed in JAVA_HOME=... is incorrect"),
# so the node is started directly with the command line ignite.sh builds: the shipped default JVM_OPTS "-Xms1g -Xmx1g -server -XX:+AggressiveOpts
# -XX:MaxMetaspaceSize=256m" (shipped heap, shipped GC = JDK default G1), the 4 --add-exports of the launcher's "Java 9 compatibility" block (its 5th flag,
# --add-modules java.xml.bind, names a module that JDK 11 no longer has and is left out), -DIGNITE_HOME, -DIGNITE_PROG_NAME, the class path of bin/include/setenv.sh
# (libs/* then every libs/ subfolder except optional) and main class org.apache.ignite.startup.cmdline.CommandLineStartup <config>.
# Deviations from the launcher defaults, each a launcher flag: -v (-DIGNITE_QUIET=false, INFO log on the console, as in the survey; the console goes to
# /logs/ignite_<mode>_<ts>.log) and -nojmx (no remote JMX agent: no JMX port, no JMX use in this bench). -DIGNITE_SUCCESS_FILE (ignite.sh restart loop) is not used:
# no restart loop. Not set (survey only): IGNITE_UPDATE_NOTIFIER, IGNITE_PERFORMANCE_SUGGESTIONS_DISABLED (both act only after the node has joined, which never happens).
# The survey's step E heap (-Xms16g -Xmx16g -Xmn12g) is NOT used.
# ActiveProcessorCount=4 is ADDED (user rule 2026-12-08: APC where the boot fails or idles near the limit because pools are sized by CPU count): boot test 2026-12-27
# without it boots at nofile 1024 on the 512-CPU host but idles at 835-837 fds (534 pipes + 267 eventpoll = NIO selectors sized by CPU count:
# "TcpCommunicationSpi ... selectorsCnt=256" in the boot log; 1723 threads), leaving about 187 fds for the leak (survey with APC=4: 78 fds at boot).
# Bench convention: JAVA_TOOL_OPTIONS also carries -Djava.io.tmpdir=/work/tmp (temp files inside the container's work dir, as in the other scenarios).
# Smoke 2026-12-27 WITHOUT APC (earlier boot.sh): 1.0 leaked unconnected socket per 2 s join round, no young GC from boot to EMFILE, JDK EMFILE note at 375 s after
# boot ready (186 triggers); the node logs nothing about it (sendMessageDirectly logs the IOException at DEBUG only) and keeps running at 1024.
# Smoke 2026-12-27 WITH APC=4 (this boot.sh): idle 81-84 fds; young GC #1 at 1597-1602 s closed all leaked sockets (879 -> 79 fds, 800 -> 1 unconnected);
# cycle 2 reached EMFILE (JDK note) at 3500 s after boot ready (1729 triggers) with eden 45 of 50 MB used, i.e. only minutes before the next young GC: a GC race.
# State: /work/run and the dist's work dir (marshaller, logs of the node) are wiped at every boot; the previous node is stopped.
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
NH=10                                    # unresolvable ipFinder addresses (scenario design knob; 1 = survey / issue condition; 10 = user decision 2026-12-28 (S16 #2): amplification to avoid the GC race under APC=4, disclosed in the result table)
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-ignite-fabric-2.6.0-bin
PAT='org.apache.ignite.startup.cmdline.CommandLineStartup'
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk -v p="$PAT" 'index($0, p) && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk -v p="$PAT" 'index($0, p) && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

IH="/work/$DIST"
[ -f "$IH/libs/ignite-core-2.6.0.jar" ] || { echo "BOOT_FAILED: $IH missing (python3 sc.py fetch 42)" >&2; exit 1; }
rm -rf /work/run /work/tmp "$IH/work"
mkdir -p /work/run /work/tmp "$LOG_DIR"
ADDRS=""
for k in $(seq 1 $NH); do ADDRS="$ADDRS<value>nohost$k.invalid:47500</value>"; done
cat > /work/run/ignite-unresolved.xml <<EOC
<?xml version="1.0" encoding="UTF-8"?>
<beans xmlns="http://www.springframework.org/schema/beans" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:schemaLocation="http://www.springframework.org/schema/beans http://www.springframework.org/schema/beans/spring-beans.xsd">
  <bean class="org.apache.ignite.configuration.IgniteConfiguration">
    <property name="discoverySpi"><bean class="org.apache.ignite.spi.discovery.tcp.TcpDiscoverySpi"><property name="ipFinder"><bean class="org.apache.ignite.spi.discovery.tcp.ipfinder.vm.TcpDiscoveryVmIpFinder"><property name="addresses"><list>$ADDRS</list></property></bean></property></bean></property>
  </bean>
</beans>
EOC
echo "$NH" > /work/run/nh
CP="$IH/libs/*"
for d in "$IH"/libs/*; do [ -d "$d" ] && [ "$d" != "$IH/libs/optional" ] && CP="$CP:$d/*"; done
JVM_OPTS=(-Xms1g -Xmx1g -server -XX:+AggressiveOpts -XX:MaxMetaspaceSize=256m)
J9=(--add-exports java.base/jdk.internal.misc=ALL-UNNAMED --add-exports java.base/sun.nio.ch=ALL-UNNAMED
    --add-exports java.management/com.sun.jmx.mbeanserver=ALL-UNNAMED --add-exports jdk.internal.jvmstat/sun.jvmstat.monitor=ALL-UNNAMED)
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4 -Djava.io.tmpdir=/work/tmp"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/ignite_${MODE}_${TS}.log"
echo "$BOOT_LOG" > /work/run/ignite_log_path
( cd "$IH"; ulimit -n "$FD_LIMIT"
  exec setsid "$JAVA_HOME/bin/java" "${J9[@]}" "${JVM_OPTS[@]}" "${OPTS[@]}" -DIGNITE_QUIET=false -DIGNITE_HOME="$IH" -DIGNITE_PROG_NAME=bin/ignite.sh \
    -cp "$CP" "$PAT" /work/run/ignite-unresolved.xml ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  (exec 3<>/dev/tcp/127.0.0.1/47500) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk -v p="$PAT" 'index($0, p) && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
