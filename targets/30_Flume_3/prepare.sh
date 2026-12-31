#!/bin/bash
# 30_Flume_3 prepare (inside the container, after the health check, before any trigger): create the FLUME-2905 condition once.
# 1. A separate process (driver/busy_ports.py) holds NT ports 127.0.0.1:44441 .. 44440+NT ("Address already in use" for anyone else).
# 2. The agent config is replaced (atomic mv) by s0 + NT netcat sources s1..sNT on those ports; the agent's config poller (30 s) reloads it.
# 3. Wait until every new source has failed to start at least once (NT "Unable to bind to socket" lines).
# From then on LifecycleSupervisor retries start() of every sK every 3 s, and every failed start leaks one ServerSocketChannel: NT fds per 3 s.
# SCENARIO DESIGN CHOICE: NT=10 sources (each its own busy port, all added by the same config change), the analogue of the 10-file multitail of 20_Flume_2.
# Every extra fd comes from the same leak line (NetcatSource.java L165, closed by the upstream fix). With NT=1 (the survey) the leak is 1 fd per 3 s,
# about 45 min to 1024; with NT=10 about 4.5 min. NT stays <= 10 = core threads of the supervisor's ScheduledThreadPoolExecutor, so every source keeps its 3 s pace.
set -u
NT=10
FLOG=$(cat /work/run/flume_log_path)
CONF=/work/run/flconf/a1.conf
[ -f "$FLOG" ] || { echo "prepare: flume log $FLOG missing" >&2; exit 1; }
PORTS=$(seq 44441 $((44440 + NT)))
rm -f /work/run/busy_ports.pid
setsid python3 /scenario/driver/busy_ports.py /work/run/busy_ports.pid $PORTS < /dev/null > /logs/busy_ports.out 2>&1 &
for i in $(seq 1 50); do [ -s /work/run/busy_ports.pid ] && break; sleep 0.2; done
[ -s /work/run/busy_ports.pid ] || { echo "prepare: port holder did not start" >&2; cat /logs/busy_ports.out >&2; exit 1; }
HP=$(cat /work/run/busy_ports.pid)
SRCS="s0"; for k in $(seq 1 $NT); do SRCS="$SRCS s$k"; done
{
  echo "a1.sources = $SRCS"
  echo "a1.channels = c1"
  echo "a1.sinks = k1"
  echo "a1.sources.s0.type = netcat"
  echo "a1.sources.s0.bind = 127.0.0.1"
  echo "a1.sources.s0.port = 44440"
  echo "a1.sources.s0.channels = c1"
  for k in $(seq 1 $NT); do
    echo "a1.sources.s$k.type = netcat"
    echo "a1.sources.s$k.bind = 127.0.0.1"
    echo "a1.sources.s$k.port = $((44440 + k))"
    echo "a1.sources.s$k.channels = c1"
  done
  echo "a1.channels.c1.type = memory"
  echo "a1.channels.c1.capacity = 1000"
  echo "a1.sinks.k1.type = logger"
  echo "a1.sinks.k1.channel = c1"
} > /work/run/flconf/a1.conf.new
sleep 1                                   # the poller compares mtimes in whole seconds
mv /work/run/flconf/a1.conf.new "$CONF"
echo "$NT" > /work/run/nt
N0=$(grep -c 'Unable to bind to socket' "$FLOG")
for i in $(seq 1 90); do
  [ -d "/proc/$HP" ] || { echo "prepare: port holder $HP died" >&2; exit 1; }
  n=$(grep -c 'Unable to bind to socket' "$FLOG")
  [ $((n - N0)) -ge "$NT" ] && { echo "prepare done: $((n - N0)) bind failures after $((i / 2)) s, NT=$NT, holder pid $HP"; exit 0; }
  sleep 0.5
done
echo "prepare: config reload did not produce $NT bind failures in 45 s (got $(( $(grep -c 'Unable to bind to socket' "$FLOG") - N0 )))" >&2
exit 1
