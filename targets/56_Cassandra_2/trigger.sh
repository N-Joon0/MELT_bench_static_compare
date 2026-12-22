#!/bin/bash
# 56_Cassandra_2 (CASSANDRA-3257), inside the container: trigger.sh ; one trigger = restart of node2 (127.0.0.2): stop the node2 JVM (TERM, KILL after 30 s), start it again
# with the boot settings, wait until the new JVM listens on 127.0.0.2:9160 and node1 (the target JVM) lists both nodes Up in nodetool ring. Optional extra downtime DOWN_S (default 0).
# While node2 is unreachable, node1 still sends gossip messages to it; OutboundTcpConnection.connect retries every 100 ms (up to rpc_timeout) and every attempt calls
# SSLFactory.getSocket -> createSSLContext before the TCP connect fails, so every attempt leaves /work/ks/.keystore and /work/ks/.truststore open (2 fds per attempt).
# Measured 2026-12-22 (5 triggers each): about 7 leaked fds per plain restart (20 per second of extra downtime); s1: EMFILE after 146 / 164 / 178 triggers (516-604 s),
# 986 of 1024 fds keystore/truststore. Replaces the disablegossip/enablegossip flap (one reconnect = 2 fds per trigger; at 20 sessions the sessions rode on one flap).
set -u
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64
export PATH="$JAVA_HOME/bin:$PATH"
DOWN_S="${DOWN_S:-0}"
N2() { ps -eo pid,args | awk '/CassandraDaemon/ && /\/work\/conf2:/ && !/awk/ {print $1}' | head -1; }
N1=$(ps -eo pid,args | awk '/CassandraDaemon/ && /\/work\/conf1:/ && !/awk/ {print $1}' | head -1)
[ -n "$N1" ] || { echo "node1 not running" >&2; exit 1; }
FD_LIMIT=$(awk '/Max open files/ {print $4}' /proc/$N1/limits)
P=$(N2)
if [ -n "$P" ]; then
  kill -TERM "$P"
  for i in $(seq 1 60); do kill -0 "$P" 2>/dev/null || break; sleep 0.5; done
  kill -0 "$P" 2>/dev/null && kill -9 "$P"
fi
sleep "$DOWN_S"
( cd /work/apache-cassandra-0.8.6 && export CASSANDRA_CONF=/work/conf2 JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4" \
    JVM_EXTRA_OPTS="-Djava.security.properties=/work/java.security.override -Djava.io.tmpdir=/work/tmp" && ulimit -n "$FD_LIMIT" && exec setsid bin/cassandra -f ) \
  < /dev/null >> /logs/boot_node2.log 2>&1 &
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=2"
for i in $(seq 1 240); do (exec 3<>/dev/tcp/127.0.0.2/9160) 2>/dev/null && break; sleep 0.5; done   # the new node2 JVM is up (thrift port)
for i in $(seq 1 120); do
  [ "$(/work/apache-cassandra-0.8.6/bin/nodetool -h 127.0.0.1 -p 7199 ring 2>/dev/null | grep -c ' Up ')" -ge 2 ] && exit 0
  sleep 1
done
echo "node2 not Up in node1's ring after restart" >&2
exit 1
