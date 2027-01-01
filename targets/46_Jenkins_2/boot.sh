#!/bin/bash
# 46_Jenkins_2 boot script (MELT_bench: /work = base dir of the container, /logs = log dir). Usage: boot.sh <baseline> <fd_limit>
# Jenkins 2.541.3 (war-stable) with the mcp-server plugin 0.217 (PR 279: the listening SSE stream replaced on a client reconnect is never closed). JDK 21 (the target's own JDK), setup wizard off
# (no security), fresh JENKINS_HOME from the plugin template at every boot. The server is started as `winstone.Launcher` from winstone.jar (what `java -jar jenkins.war` unpacks and runs), so that the
# jar that carries Jetty can be woven / instrumented; the manifest's Add-Opens of the war are given explicitly. Shipped heap policy (no -Xmx), no ActiveProcessorCount flag (boot test 2026-12-08: starts without it).
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-21-openjdk-amd64}"
DIST=jenkins
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }

# a server of an earlier boot may still run in this container: stop it and wait until it is gone
# (SC: stopped by PID, not by pkill -f)
srv_pids() { ps -eo pid,args | awk '/java/ && /winstone\.Launcher/ && !/awk/ {print $1}'; }
for _p in $(srv_pids); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(srv_pids)" ] && break; sleep 1; done
sleep 1

H="/work/$DIST"
rm -rf /work/jhome /work/tmp
mkdir -p /work/jhome /work/tmp "$LOG_DIR"
cp -r "$H/jhome_template/plugins" /work/jhome/plugins
export JENKINS_HOME=/work/jhome
TS="$(date +%s)"
BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.log"
( ulimit -n "$FD_LIMIT"; cd "$H" && exec setsid "$JAVA_HOME/bin/java" -Djava.io.tmpdir=/work/tmp -Djenkins.install.runSetupWizard=false \
    --add-opens java.base/java.lang=ALL-UNNAMED --add-opens java.base/java.io=ALL-UNNAMED --add-opens java.base/java.util=ALL-UNNAMED "${OPTS[@]}" \
    -cp "$H/winstone.jar" winstone.Launcher --warfile="$H/jenkins.war" --httpPort=8080 ) < /dev/null >> "$BOOT_LOG" 2>&1 &
SERVER_PID=$!
BOOT_OK="no"
for i in $(seq 1 180); do
  if grep -q "Jenkins is fully up and running" "$BOOT_LOG" 2>/dev/null; then BOOT_OK="yes"; break; fi
  kill -0 "$SERVER_PID" 2>/dev/null || break
  sleep 1
done
if [ "$BOOT_OK" != "yes" ]; then echo "BOOT_FAILED" >&2; tail -12 "$BOOT_LOG" >&2; kill -9 "$SERVER_PID" 2>/dev/null; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$BOOT_LOG"
