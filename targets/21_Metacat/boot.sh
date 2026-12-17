#!/bin/bash
# 21_Metacat boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# NCEAS Metacat 2.13.0 (metacat.war on Apache Tomcat 9.0.39, scenarios/21_Metacat/fetch.sh) on JDK 11, NCEAS/metacat#1458: MNResourceHandler.getObject never closes the stream returned by
# MNodeService.get, so every DataONE getObject leaves the data file open. Second system: PostgreSQL 14 from Ubuntu apt, installed inside the container at the first boot (needs network), user/db metacat.
# Shipped heap (Tomcat default, no -Xmx). BASELINE ONLY for now: aj / rm legs are added when the MELT side is built.
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
PORT=8080
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
export PATH="$JAVA_HOME/bin:$PATH"
DIST=apache-tomcat-9.0.39
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
mkdir -p "$LOG_DIR"

for _p in $(ps -eo pid,args | awk '/org.apache.catalina.startup.Bootstrap/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/org.apache.catalina.startup.Bootstrap/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

# PostgreSQL (once per container: apt install; every boot: start the cluster)
if ! command -v pg_ctlcluster >/dev/null 2>&1; then
  ( export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq postgresql-14 ) > "$LOG_DIR/apt_postgres.log" 2>&1 || { echo "BOOT_FAILED: apt install postgresql-14 failed" >&2; tail -5 "$LOG_DIR/apt_postgres.log" >&2; exit 1; }
fi
pg_ctlcluster 14 main status >/dev/null 2>&1 || pg_ctlcluster 14 main start || { echo "BOOT_FAILED: postgres did not start" >&2; exit 1; }
for i in $(seq 1 30); do pg_isready -q && break; sleep 1; done

# PostgreSQL role / database (once per container)
if [ ! -f /var/lib/postgresql/.melt_db_ready ]; then
  sed -i 's/scram-sha-256/md5/' /etc/postgresql/14/main/pg_hba.conf   # the JDBC driver below has no SCRAM support
  sed -i 's/^#password_encryption.*/password_encryption = md5/' /etc/postgresql/14/main/postgresql.conf
  pg_ctlcluster 14 main restart; sleep 3
  su postgres -c "psql -tAc \"SELECT 1 FROM pg_roles WHERE rolname='metacat'\"" | grep -q 1 || su postgres -c "psql -qc \"CREATE ROLE metacat LOGIN PASSWORD 'metacat'\""
  su postgres -c "psql -tAc \"SELECT 1 FROM pg_database WHERE datname='metacat'\"" | grep -q 1 || su postgres -c "createdb -O metacat metacat"
  su postgres -c "psql -tAc \"SELECT 1 FROM pg_database WHERE datname='metacat'\"" | grep -q 1 || { echo "BOOT_FAILED: creating the metacat database failed" >&2; exit 1; }
  touch /var/lib/postgresql/.melt_db_ready
fi

cd "/work/$DIST" || exit 1
P=webapps/metacat/WEB-INF/metacat.properties
[ -f $P.orig ] || cp $P $P.orig
rm -rf /work/tmp temp work logs
mkdir -p /work/tmp "$LOG_DIR" /var/metacat
export CATALINA_OPTS="-Dorg.apache.tomcat.util.buf.UDecoder.ALLOW_ENCODED_SLASH=true -Djava.locale.providers=COMPAT -Djava.io.tmpdir=/work/tmp"
export CATALINA_OUT="$LOG_DIR/catalina.out" CATALINA_TMPDIR=/work/tmp
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
start_tomcat() { ( ulimit -n "$FD_LIMIT" && exec setsid bin/catalina.sh run ) < /dev/null >> "$BOOT_LOG" 2>&1 & }
stop_tomcat() {
  for _p in $(ps -eo pid,args | awk '/org.apache.catalina.startup.Bootstrap/ && /java/ && !/awk/ {print $1}'); do kill -9 "$_p" 2>/dev/null; done
  # static_compare: wait until the process is gone and port $PORT is free again (on a loaded host the next start failed with `BindException: Address already in use`)
  for _w in $(seq 1 60); do
    [ -z "$(ps -eo pid,args | awk '/org.apache.catalina.startup.Bootstrap/ && /java/ && !/awk/ {print $1}')" ] && ! (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null && break
    sleep 1
  done
  sleep 2
}

# static_compare: the container survives `sc.py reset` (which recreates /work), MELT_bench starts from a new container: configure again when /work was reset, i.e. also test a marker inside /work
if [ ! -f /var/metacat/.melt_configured ] || [ ! -f /work/.melt_configured ]; then
  # first boot of this container: Metacat is configured through its own admin pages (driver/configure.sh), then Tomcat is restarted
  cp $P.orig $P
  rm -rf /var/metacat/*
  # static_compare: a second configuration starts from an empty database (the first run left test.1 revision 1 in it)
  su postgres -c "psql -qc 'DROP DATABASE IF EXISTS metacat'" && su postgres -c "createdb -O metacat metacat" || { echo "BOOT_FAILED: recreating the metacat database failed" >&2; exit 1; }
  start_tomcat
  for i in $(seq 1 180); do [ "$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1:$PORT/metacat/admin)" = "200" ] && break; sleep 1; done
  bash /scenario/driver/configure.sh > "$LOG_DIR/configure.log" 2>&1 || { echo "BOOT_FAILED: configure.sh failed" >&2; tail -8 "$LOG_DIR/configure.log" >&2; exit 1; }
  touch /var/metacat/.melt_configured /work/.melt_configured
  stop_tomcat
fi
start_tomcat
BOOT_OK="no"
for i in $(seq 1 240); do
  if [ "$(curl -s -o /dev/null -m 3 -w '%{http_code}' "http://127.0.0.1:$PORT/metacat/d1/mn/v2/monitor/ping")" = "200" ]; then BOOT_OK="yes"; break; fi
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/org.apache.catalina.startup.Bootstrap/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -12 "$BOOT_LOG" >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
