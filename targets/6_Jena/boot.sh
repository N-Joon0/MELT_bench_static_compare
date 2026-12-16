#!/bin/bash
# 6_Jena boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline|aj|rm> <fd_limit>
# Apache Jena Fuseki 3.8.0 (JENA-1586): a TDB2 dataset that is created and deleted through the admin API keeps about 43 file handles open (the database is never expelled from the store connection cache).
# Modes: baseline = stock distribution; aj = BASE leg (fuseki-server.jar woven with the call-site timing aspect); rm = MELT leg (woven, statically instrumented by rm-all.jar, plus the RM javaagent).
# Legs are built by scripts/rq/build_melt.py. No ActiveProcessorCount flag: boot test 2026-12-08 starts at nofile 1024 on the 512-CPU host without it. No -Xmx (shipped JVM heap policy).
set -u
MODE="${1:?baseline|aj|rm}"
FD_LIMIT="${2:?fd_limit}"
PORT=3030
STATE_DIR=/work/run
LOG_DIR=/logs
JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-11-openjdk-amd64}"
DIST=apache-jena-fuseki-3.8.0
MELT_FLAGS=()
case "$MODE" in
  baseline) ;;
  aj|rm)
    [ "$MODE" = "rm" ] && DIST="$DIST-melt" || DIST="$DIST-aj"
    M="/work/$DIST/melt"
    [ -f "$M/stamp.json" ] || { echo "BOOT_FAILED: $M/stamp.json missing (run scripts/rq/build_melt.py 6_Jena)" >&2; exit 1; }
    BCP="$M/melt-aj.jar:$M/aspectjrt.jar"
    MELT_FLAGS=(-Dmelt.aj.log="${AJ_LOG_FILE:-/logs/aj.bin}")
    if [ "$MODE" = "rm" ]; then
      BCP="$M/rm-all.jar:$BCP"
      mkdir -p "${RM_LOG_DIR:-/logs/rm}"
      # Fuseki sets log4j.configuration (a jar: URI of its own log4j.properties): RM's log4j2 would read it and write no rm.log; the explicit log4j2.configurationFile fixes that.
      MELT_FLAGS+=(--add-opens java.base/sun.nio.ch=ALL-UNNAMED --add-opens java.base/sun.nio.fs=ALL-UNNAMED --add-opens java.base/java.io=ALL-UNNAMED
                   "-javaagent:$M/rm-all.jar" -DLOG_BASE="${RM_LOG_DIR:-/logs/rm}" -DLOG_NAME=rm.log -DLOG_LEVEL=DEBUG \
                   "-Dlog4j2.configurationFile=jar:file:$M/rm-all.jar!/log4j2.xml" "-Drm.reclaimBatchSize=${RM_RECLAIM_BATCH:-102}")
      [ -z "${RM_EXTRA_OPTS:-}" ] || { read -ra _x <<< "$RM_EXTRA_OPTS"; MELT_FLAGS+=("${_x[@]}"); }
    fi
    MELT_FLAGS=("-Xbootclasspath/a:$BCP" "${MELT_FLAGS[@]}")
    ;;
  *) echo "BOOT_FAILED: unsupported mode $MODE" >&2; exit 1 ;;
esac

# a server of an earlier boot may still run in this container: stop it and wait until it is gone
pkill -9 -f "fuseki-server.jar" >/dev/null 2>&1
for _w in $(seq 1 30); do pgrep -f "fuseki-server.jar" >/dev/null 2>&1 || break; sleep 1; done
sleep 1

# fresh FUSEKI_BASE every boot: datasets of an earlier boot would change the fd count
rm -rf "$STATE_DIR"
mkdir -p "$STATE_DIR/base" "$LOG_DIR"
# the admin API (/$/**) answers only to localhost by default; the generator is in another container: open it (the generated default shiro.ini with the localhost filter removed)
cat > "$STATE_DIR/base/shiro.ini" <<'EOS'
[main]
ssl.enabled = false
plainMatcher=org.apache.shiro.authc.credential.SimpleCredentialsMatcher
iniRealm.credentialsMatcher = $plainMatcher
[users]
admin=pw
[roles]
[urls]
/$/status = anon
/$/ping   = anon
/$/** = anon
/**=anon
EOS

export JAVA_HOME
export FUSEKI_HOME="/work/$DIST"
export FUSEKI_BASE="$STATE_DIR/base"
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
CMD=("$JAVA_HOME/bin/java" "${MELT_FLAGS[@]}" -jar "/work/$DIST/fuseki-server.jar" "--port=$PORT")
( cd "/work/$DIST" && ulimit -n "$FD_LIMIT" && exec setsid "${CMD[@]}" ) < /dev/null >> "$BOOT_LOG" 2>&1 &
SERVER_PID=$!
BOOT_OK="no"
for i in $(seq 1 90); do
  if curl -s -o /dev/null -m 2 "http://127.0.0.1:$PORT/\$/ping"; then BOOT_OK="yes"; break; fi
  kill -0 "$SERVER_PID" 2>/dev/null || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" >&2; kill -9 "$SERVER_PID" 2>/dev/null; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
