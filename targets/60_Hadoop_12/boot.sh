#!/bin/bash
# 60_Hadoop_12 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Apache Hadoop 2.6.5 NameNode (HADOOP-11414 / survey R12-07): FileBasedIPList#readLines leaks the FileReader when readLine throws. The variable whitelist file is re-read
# (CacheableIPList#isIn) at every SASL negotiation once the cache time is over, so with the read failing every Kerberos client connection leaves one fd open.
# Second system (survey): a Kerberos KDC (krb5-kdc krb5-admin-server krb5-user from Ubuntu apt, installed inside the container at the first boot, needs network). Realm EXAMPLE.COM,
# principals nn/<container hostname> (keytab /work/krb/nn.keytab) and hdfsuser (keytab /work/krb/hdfsuser.keytab). The read failure is simulated with strace (cap SYS_PTRACE, scenario.json docker.cap_add).
# CUSTOM SETTINGS (leak path, not distribution defaults): hadoop.security.authentication=kerberos, hadoop.rpc.protection=authentication,privacy, saslproperties.resolver.class=WhitelistBasedResolver
# with fixed/variable whitelist files and variablewhitelist.cache.secs=1 (default 3600; needed so every connection reloads the list). Daemon heap: shipped (bin/hdfs -Xmx1000m). Run as root.
# BASELINE ONLY. State (/work/data) is wiped at every boot. Booted without ActiveProcessorCount first (rule 2026-12-08).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
H=/work/hadoop-2.6.5
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
for _p in $(ps -eo pid,args | awk '/org.apache.hadoop.hdfs.server.namenode.NameNode/ && /[j]ava/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _p in $(ps -eo pid,args | awk '/krb5kdc/ && !/awk/ {print $1}'); do kill "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.hadoop.hdfs.server.namenode.NameNode/ && /[j]ava/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1
mkdir -p "$LOG_DIR/nn"

# The clients must reach the NameNode over the container IP, not over 127.0.0.1: CombinedIPWhiteList#isIn returns true for 127.0.0.1 before it looks at any list, so a loopback client never
# reloads the variable whitelist. HOST = container hostname (resolves to the container IP through /etc/hosts).
HOST=$(hostname)
# Kerberos packages (once per container: apt install)
if ! command -v krb5kdc >/dev/null 2>&1; then
  ( export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq krb5-kdc krb5-admin-server krb5-user ) > "$LOG_DIR/apt_krb5.log" 2>&1 || { echo "BOOT_FAILED: apt install krb5 failed" >&2; tail -5 "$LOG_DIR/apt_krb5.log" >&2; exit 1; }
  dpkg -l | awk '/krb5/ {print $2, $3}' >> "$LOG_DIR/apt_krb5.log"
fi

# KDC (every boot: new database, keytabs)
mkdir -p /etc/krb5kdc /var/lib/krb5kdc /work/krb
cat > /etc/krb5.conf <<EOC
[libdefaults]
  default_realm = EXAMPLE.COM
  dns_lookup_kdc = false
  dns_lookup_realm = false
  rdns = false
  dns_canonicalize_hostname = false
  forwardable = true
[realms]
  EXAMPLE.COM = {
    kdc = localhost:88
  }
EOC
cat > /etc/krb5kdc/kdc.conf <<EOC
[kdcdefaults]
  kdc_ports = 88
[realms]
  EXAMPLE.COM = {
    database_name = /var/lib/krb5kdc/principal
    key_stash_file = /etc/krb5kdc/.k5.EXAMPLE.COM
    max_life = 24h 0m 0s
  }
EOC
rm -f /var/lib/krb5kdc/principal* /etc/krb5kdc/.k5.EXAMPLE.COM /work/krb/*.keytab
kdb5_util create -s -r EXAMPLE.COM -P melt-master > "$LOG_DIR/kdb5.log" 2>&1 || { echo "BOOT_FAILED: kdb5_util create" >&2; tail -5 "$LOG_DIR/kdb5.log" >&2; exit 1; }
kadmin.local -q "addprinc -randkey nn/$HOST@EXAMPLE.COM" >> "$LOG_DIR/kdb5.log" 2>&1
kadmin.local -q "ktadd -k /work/krb/nn.keytab nn/$HOST@EXAMPLE.COM" >> "$LOG_DIR/kdb5.log" 2>&1
kadmin.local -q "addprinc -randkey hdfsuser@EXAMPLE.COM" >> "$LOG_DIR/kdb5.log" 2>&1
kadmin.local -q "ktadd -k /work/krb/hdfsuser.keytab hdfsuser@EXAMPLE.COM" >> "$LOG_DIR/kdb5.log" 2>&1
krb5kdc >> "$LOG_DIR/kdc.out" 2>&1
for i in $(seq 1 20); do (exec 3<>/dev/tcp/127.0.0.1/88) 2>/dev/null && break; sleep 1; done
[ -s /work/krb/nn.keytab ] && [ -s /work/krb/hdfsuser.keytab ] || { echo "BOOT_FAILED: keytabs missing" >&2; tail -8 "$LOG_DIR/kdb5.log" >&2; exit 1; }

# Hadoop configuration
rm -rf /work/data /work/tmp /work/conf /work/pids
mkdir -p /work/data /work/tmp/hadoop /work/conf /work/pids
cp -r "$H/etc/hadoop/." /work/conf/
printf '10.255.255.1\n' > /work/whitelist_fixed
printf '127.0.0.0/8\n' > /work/whitelist_var
cat > /work/conf/core-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>fs.defaultFS</name><value>hdfs://$HOST:9000</value></property>
  <property><name>hadoop.tmp.dir</name><value>/work/tmp/hadoop</value></property>
  <property><name>hadoop.security.saslproperties.resolver.class</name><value>org.apache.hadoop.security.WhitelistBasedResolver</value></property>
  <property><name>hadoop.security.sasl.fixedwhitelist.file</name><value>/work/whitelist_fixed</value></property>
  <property><name>hadoop.security.sasl.variablewhitelist.enable</name><value>true</value></property>
  <property><name>hadoop.security.sasl.variablewhitelist.file</name><value>/work/whitelist_var</value></property>
  <property><name>hadoop.security.sasl.variablewhitelist.cache.secs</name><value>1</value></property>
  <property><name>hadoop.security.authentication</name><value>kerberos</value></property>
  <property><name>hadoop.rpc.protection</name><value>authentication,privacy</value></property>
</configuration>
EOC
cat > /work/conf/hdfs-site.xml <<EOC
<?xml version="1.0"?>
<configuration>
  <property><name>dfs.replication</name><value>1</value></property>
  <property><name>dfs.namenode.rpc-bind-host</name><value>0.0.0.0</value></property>
  <property><name>dfs.namenode.name.dir</name><value>/work/data/nn</value></property>
  <property><name>dfs.namenode.kerberos.principal</name><value>nn/_HOST@EXAMPLE.COM</value></property>
  <property><name>dfs.namenode.keytab.file</name><value>/work/krb/nn.keytab</value></property>
  <property><name>dfs.block.access.token.enable</name><value>true</value></property>
  <property><name>dfs.webhdfs.enabled</name><value>false</value></property>
</configuration>
EOC
cat > /work/tmp/env.sh <<EOC
export JAVA_HOME=$JAVA_HOME
export PATH=\$JAVA_HOME/bin:\$PATH
export HOME=/root HADOOP_CONF_DIR=/work/conf HADOOP_PREFIX=$H HADOOP_HOME=$H HADOOP_ROOT_LOGGER=INFO,console HADOOP_LOG_DIR=$LOG_DIR/nn
export KRB5CCNAME=/work/tmp/krb5cc_hdfsuser
EOC
. /work/tmp/env.sh
$H/bin/hdfs namenode -format -force -nonInteractive > "$LOG_DIR/nn/format.out" 2>&1 || { echo "BOOT_FAILED: namenode -format" >&2; tail -5 "$LOG_DIR/nn/format.out" >&2; exit 1; }
cat > /work/tmp/run_nn.sh <<EOS
. /work/tmp/env.sh
ulimit -n $FD_LIMIT
exec $H/bin/hdfs namenode
EOS
BOOT_LOG="$LOG_DIR/boot_${MODE}_$(date +%s).log"
( setsid bash /work/tmp/run_nn.sh > "$LOG_DIR/nn/namenode.out" 2>&1 ) < /dev/null >> "$BOOT_LOG" 2>&1 &
BOOT_OK="no"
for i in $(seq 1 120); do
  if (exec 3<>/dev/tcp/127.0.0.1/9000) 2>/dev/null; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.hadoop.hdfs.server.namenode.NameNode/ && /[j]ava/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -10 "$LOG_DIR/nn/namenode.out" >&2; exit 1; fi
echo "$SERVER_PID" > /work/pids/nn.pid
# sanity: one Kerberos client connection (no fault injection) must work
kinit -kt /work/krb/hdfsuser.keytab hdfsuser@EXAMPLE.COM >> "$BOOT_LOG" 2>&1
for i in $(seq 1 30); do HADOOP_ROOT_LOGGER=ERROR,console $H/bin/hdfs dfs -ls / >> "$BOOT_LOG" 2>&1 && break; sleep 2; done
HADOOP_ROOT_LOGGER=ERROR,console $H/bin/hdfs dfs -ls / > /dev/null 2>&1 || { echo "BOOT_FAILED: kerberos client cannot list /" >&2; tail -10 "$BOOT_LOG" >&2; exit 1; }
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
