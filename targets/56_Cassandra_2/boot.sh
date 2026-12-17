#!/bin/bash
# 56_Cassandra_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Cassandra 0.8.6 (CASSANDRA-3257): SSLFactory.createSSLContext opens the keystore and the truststore files and never closes them; OutboundTcpConnection.connect calls it for every outbound
# internode connect, so every reconnect leaves 2 fds (/work/ks/.keystore, /work/ks/.truststore) open in the node that connects. Two nodes in this container: node1 on 127.0.0.1 (the target
# process, conf /work/conf1, JMX 7199) and node2 on 127.0.0.2 (conf /work/conf2, JMX 7200), seed 127.0.0.1, internode_encryption: all, JKS stores made here with keytool (RSA 2048, password
# 'cassandra' = the default of the shipped cassandra.yaml). JDK 11 edits of the survey: cassandra-env.sh without -XX:ThreadPriorityPolicy=42 and -XX:+UseParNewGC, -Xss256k, and
# -Djava.security.properties=driver/java.security.override (jdk.tls.disabledAlgorithms of the image JDK without TLS_RSA_*: JDK 11.0.32 disables the only suites Cassandra 0.8.6 offers).
# Heap as computed by the shipped script. State is wiped at every boot. BASELINE ONLY for now: aj / rm legs are added when the MELT side is built.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=apache-cassandra-0.8.6
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

for _p in $(ps -eo pid,args | awk '/CassandraDaemon/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/CassandraDaemon/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

rm -rf /work/data1 /work/data2 /work/tmp /work/ks /work/conf1 /work/conf2
mkdir -p /work/data1 /work/data2 /work/tmp /work/ks "$LOG_DIR"
cp /scenario/driver/java.security.override /work/java.security.override
cd /work/ks || exit 1
keytool -genkeypair -alias cassandra -keyalg RSA -keysize 2048 -dname "CN=cassandra" -validity 3650 -keystore /work/ks/.keystore -storepass cassandra -keypass cassandra > /work/tmp/keytool1.out 2>&1 \
  && keytool -exportcert -alias cassandra -keystore /work/ks/.keystore -storepass cassandra -file /work/ks/node.cer > /work/tmp/keytool2.out 2>&1 \
  && keytool -importcert -noprompt -alias cassandra -file /work/ks/node.cer -keystore /work/ks/.truststore -storepass cassandra > /work/tmp/keytool3.out 2>&1 \
  || { echo "BOOT_FAILED: keytool" >&2; cat /work/tmp/keytool*.out >&2; exit 1; }

mkconf() { # N ADDR JMXPORT TOKEN
  local N=$1 A=$2 JP=$3 TOK=$4 C=/work/conf$1
  mkdir -p $C
  cp -r /work/$DIST/conf/. $C/
  sed -e '/ThreadPriorityPolicy=42/d' -e '/UseParNewGC/d' -e 's/-Xss128k/-Xss256k/; s/-Xss160k/-Xss256k/' -e "s/^JMX_PORT=.*/JMX_PORT=\"$JP\"/" /work/$DIST/conf/cassandra-env.sh > $C/cassandra-env.sh
  echo 'JVM_OPTS="$JVM_OPTS ${JVM_EXTRA_OPTS:-}"' >> $C/cassandra-env.sh
  sed -e "s#/var/lib/cassandra/#/work/data$N/#g" -e "s/^listen_address:.*/listen_address: $A/" -e "s/^rpc_address:.*/rpc_address: $A/" -e "s/^initial_token:.*/initial_token: $TOK/" \
      -e 's/internode_encryption: none/internode_encryption: all/' -e 's#keystore: conf/.keystore#keystore: /work/ks/.keystore#' -e 's#truststore: conf/.truststore#truststore: /work/ks/.truststore#' \
      /work/$DIST/conf/cassandra.yaml > $C/cassandra.yaml
  sed -e "s#/var/log/cassandra/system.log#$LOG_DIR/system$N.log#" /work/$DIST/conf/log4j-server.properties > $C/log4j-server.properties
}
mkconf 1 127.0.0.1 7199 0
mkconf 2 127.0.0.2 7200 85070591730234615865843651857942052864
grep -q 'internode_encryption: all' /work/conf1/cassandra.yaml || { echo "BOOT_FAILED: conf edit did not apply" >&2; exit 1; }

export JAVA_TOOL_OPTIONS="-XX:ActiveProcessorCount=4"
export JVM_EXTRA_OPTS="-Djava.security.properties=/work/java.security.override -Djava.io.tmpdir=/work/tmp"
start_node() { # N
  ( cd /work/$DIST && export CASSANDRA_CONF=/work/conf$1 && ulimit -n "$FD_LIMIT" && exec setsid bin/cassandra -f ) < /dev/null >> "$LOG_DIR/boot_node$1.log" 2>&1 &
}
start_node 1
for i in $(seq 1 120); do (exec 3<>/dev/tcp/127.0.0.1/9160) 2>/dev/null && break; sleep 1; done
start_node 2
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.2/9160) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
# wait until both nodes see each other (ring shows 2 nodes)
RING=0
for i in $(seq 1 90); do
  N=$(/work/$DIST/bin/nodetool -h 127.0.0.1 -p 7199 ring 2>/dev/null | grep -c "Up")
  [ "$N" -ge 2 ] && { RING=1; break; }
  sleep 2
done
SERVER_PID="$(ps -eo pid,args | awk '/CassandraDaemon/ && /\/work\/conf1:/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ "$RING" != 1 ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED (node2 port $BOOT_OK, ring $RING)" >&2; tail -8 "$LOG_DIR/boot_node1.log" >&2; tail -8 "$LOG_DIR/boot_node2.log" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/boot_node1.log"
