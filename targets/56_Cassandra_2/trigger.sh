#!/bin/bash
# 56_Cassandra_2 (CASSANDRA-3257), inside the container: trigger.sh ; one trigger = nodetool disablegossip then enablegossip on node2 (127.0.0.2, JMX 7200): node1 (the target JVM) convicts node2
# ("is now dead"), closes its outbound connection and reconnects when node2 is up again; OutboundTcpConnection.connect calls SSLFactory.getSocket -> createSSLContext once per connect, which leaves
# /work/ks/.keystore and /work/ks/.truststore open (2 fds per reconnect). The trigger ends when node1 has logged the node as UP again.
set -u
export JAVA_HOME=/usr/lib/jvm/java-11-openjdk-amd64
export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=2"
NT="/work/apache-cassandra-0.8.6/bin/nodetool -h 127.0.0.2 -p 7200"
L=/logs/system1.log
U0=$(grep -c "is now UP" $L)
D0=$(grep -c "is now dead" $L)
$NT disablegossip > /dev/null 2>&1 || { echo "disablegossip failed" >&2; exit 1; }
for i in $(seq 1 120); do
  [ "$(grep -c "is now dead" $L)" -gt "$D0" ] && break
  sleep 0.5
done
$NT enablegossip > /dev/null 2>&1 || { echo "enablegossip failed" >&2; exit 1; }
for i in $(seq 1 120); do
  [ "$(grep -c "is now UP" $L)" -gt "$U0" ] && exit 0
  sleep 0.5
done
echo "node2 did not come back up" >&2
exit 1
