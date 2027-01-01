#!/bin/bash
# 23_StarRocks boot script (MELT_bench: /work = base dir of the container, /logs = log dir, /scenario = this directory). Usage: boot.sh <baseline> <fd_limit>
# What leaks: StarRocks 3.5.21 FE (StarRocks/starrocks#73239). OAuth2Action.getToken (GET /api/oauth2, the OAuth2 login callback) creates a new
# java.net.http.HttpClient per callback and never closes it; the client's SelectorManager thread keeps an epoll fd and an eventfd open until a GC clears the client.
# Setup (survey R04-39): FE only (fe/ of the release tarball, no BE: FE-only statements work), JDK 17, bin/start_fe.sh --daemon, shipped heap and GC
# (fe.conf JAVA_OPTS -Xmx8192m -XX:+UseG1GC, kept as shipped). A stand-in OAuth2 identity provider (driver/idp.py, python, 127.0.0.1:9100) answers the token
# endpoint; prepare.sh creates the OAuth2 security integration "oidc"; the trigger client (driver/oauth_callback.py) holds one pending OAuth2 login open.
# Deviations from the shipped fe.conf (written fresh at every boot from conf/fe.conf.shipped, the untouched copy of the tarball's fe.conf):
#  - JAVA_OPTS gets -Dio.netty.eventLoopThreads=4 in front. Boot necessity on this 512-CPU host (like ActiveProcessorCount elsewhere): netty sizes its default
#    event loop groups by the CPU count (2 x 512; the FE HTTP boss group and, with the shipped http_worker_threads_num = 0, its worker group), the idle FE then
#    needs about 4700 fds and at nofile 1024 the FE HTTP server thread dies at boot: "failed to create a child event loop ... failed to open a new selector ...
#    java.io.IOException: Too many open files" (2026-12-27 boot without it; survey R04-39). With it the FE idles at about 650-660 fds. The survey also set
#    http_worker_threads_num = 4: not needed, the worker group follows io.netty.eventLoopThreads when that setting is 0 (HttpServer.java, Config.java).
#  - authentication_chain = native,oidc: opens the leak path (OAuth2 login needs the security integration in the chain; the shipped chain is native only).
#  - LOG_DIR, sys_log_dir and audit_log_dir = /logs (log location only; tuned_leak.py --log-emfile reads /logs/*.log), meta_dir = /work/run/meta (state wiped at
#    every boot).
# BASELINE ONLY (MELT_bench_static_compare port of the MELT_bench socket scenario: the aj / rm legs are not built here; OPTS stays empty).
set -u
MODE="${1:?baseline}"
FD_LIMIT="${2:?fd_limit}"
LOG_DIR=/logs
export JAVA_HOME="${JDK_HOME:-/usr/lib/jvm/java-17-openjdk-amd64}"
DIST=StarRocks-3.5.21-ubuntu-amd64/fe
OPTS=()
[ "$MODE" = "baseline" ] || { echo "BOOT_FAILED: only baseline is built for this target (mode $MODE)" >&2; exit 1; }
F="/work/$DIST"
[ -x "$F/bin/start_fe.sh" ] || { echo "BOOT_FAILED: $F/bin/start_fe.sh missing" >&2; exit 1; }

# stop an earlier FE and IdP of this container
for _p in $(ps -eo pid,args | awk '(/com.starrocks.StarRocksFE/ && /java/) || /driver\/idp.py/ { if (!/awk/) print $1 }'); do kill -9 "$_p" 2>/dev/null; done
for _w in $(seq 1 30); do [ -z "$(ps -eo pid,args | awk '/com.starrocks.StarRocksFE/ && /java/ && !/awk/ {print $1}')" ] && break; sleep 1; done
sleep 1

TS="$(date +%s)"
rm -rf /work/run
mkdir -p /work/run/meta "$LOG_DIR"
# earlier FE logs out of the way (tuned_leak.py --log-emfile reads /logs/*.log from offset 0; sub folders are not read)
if ls "$LOG_DIR"/fe.* >/dev/null 2>&1; then mkdir -p "$LOG_DIR/prev/$TS"; mv "$LOG_DIR"/fe.* "$LOG_DIR/prev/$TS/"; fi
rm -f "$F/bin/fe.pid"

# fe.conf = shipped fe.conf + the deviations above
C="$F/conf"
if [ ! -f "$C/fe.conf.shipped" ]; then
  grep -q 'MELT_bench 23_StarRocks' "$C/fe.conf" && { echo "BOOT_FAILED: $C/fe.conf is ours and fe.conf.shipped is missing" >&2; exit 1; }
  cp -p "$C/fe.conf" "$C/fe.conf.shipped"
fi
LEG="${OPTS[*]:-}"
sed -e "s#^JAVA_OPTS=\"#JAVA_OPTS=\"-Dio.netty.eventLoopThreads=4 ${LEG:+$LEG }#" -e 's#^LOG_DIR = .*#LOG_DIR = /logs#' "$C/fe.conf.shipped" > "$C/fe.conf"
cat >> "$C/fe.conf" <<'EOC'

# ---- MELT_bench 23_StarRocks (boot.sh; see its header) ----
meta_dir = /work/run/meta
sys_log_dir = /logs
audit_log_dir = /logs
authentication_chain = native,oidc
EOC
grep -q '^JAVA_OPTS="-Dio.netty.eventLoopThreads=4 ' "$C/fe.conf" || { echo "BOOT_FAILED: JAVA_OPTS line of fe.conf not found" >&2; exit 1; }

BOOT_LOG="$LOG_DIR/boot_${MODE}_${TS}.out"
# stand-in identity provider (token endpoint + JWKS) on 127.0.0.1:9100
( exec setsid python3 -I /scenario/driver/idp.py 9100 ) < /dev/null >> "$LOG_DIR/idp_${TS}.out" 2>&1 &
( cd "$F"; ulimit -n "$FD_LIMIT"; exec setsid bin/start_fe.sh --daemon ) < /dev/null >> "$BOOT_LOG" 2>&1 &

BOOT_OK="no"
for i in $(seq 1 180); do
  (exec 3<>/dev/tcp/127.0.0.1/8030) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/9030) 2>/dev/null && (exec 3<>/dev/tcp/127.0.0.1/9100) 2>/dev/null && { BOOT_OK="yes"; break; }
  sleep 1
done
SERVER_PID="$(ps -eo pid,args | awk '/com.starrocks.StarRocksFE/ && /java/ && !/awk/ {print $1}' | head -1)"
if [ "$BOOT_OK" != "yes" ] || [ -z "$SERVER_PID" ]; then echo "BOOT_FAILED" >&2; tail -8 "$BOOT_LOG" "$LOG_DIR/fe.out" 2>/dev/null >&2; exit 1; fi
echo "PID=$SERVER_PID"
echo "BOOT_LOG=$LOG_DIR/fe.out"
