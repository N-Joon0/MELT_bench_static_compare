#!/bin/bash
# 87_Ozone_2 trigger (HDDS-2487, since 2026-12-23; driver/trig.sh is the survey trigger, one leak per create, kept for reference). usage: trig_up.sh <unique> [k] (inside the container, as root). One container creation (`ozone scmcli create`) while strace fails the
# 4th fsync of the datanode with EIO (the .container temp file of the create), then k UpdateContainer requests for that open container over one standalone gRPC
# connection (driver/UpdateK.java) while strace fails every fsync of the datanode (each update rewrites <id>.container through ContainerDataYaml.createContainerFile,
# one fsync each). The leak line runs 1 + k times per trigger. Only one tracer per process: triggers are serialised with flock.
set -u
exec 9>/work/tmp/trig.lock
flock 9
. /work/tmp/env.sh
DN=$(cat /work/pids/dn.pid)
K=${1:-$$}
N=${2:-50}
strace -f -p $DN -e trace=fsync -e inject=fsync:error=EIO:when=4 -o /work/tmp/strace_$K.txt > /dev/null 2>&1 &
SP=$!
sleep 2
OUT=$(ozone scmcli create 2>&1 | grep -v 'Picked up\|WARNING')
sleep 1
kill $SP 2>/dev/null; wait $SP 2>/dev/null
INJ=$(grep -c INJECTED /work/tmp/strace_$K.txt)
ID=$(echo "$OUT" | grep -o 'Container [0-9]* is created' | grep -o '[0-9]*' | tail -1)
[ -n "$ID" ] || { echo "$OUT" | tail -3; echo "k=$K no container id" >&2; rm -f /work/tmp/strace_$K.txt; exit 3; }
strace -f -p $DN -e trace=fsync -e inject=fsync:error=EIO -o /work/tmp/strace_u_$K.txt > /dev/null 2>&1 &
SP=$!
sleep 2
UP=$(java -cp "/work/conf:/work/ozone-0.4.1-alpha/share/ozone/lib/*" /scenario/driver/UpdateK.java $ID $N 2>&1 | grep '^updates')
sleep 1
kill $SP 2>/dev/null; wait $SP 2>/dev/null
INJU=$(grep -c INJECTED /work/tmp/strace_u_$K.txt)
rm -f /work/tmp/strace_$K.txt /work/tmp/strace_u_$K.txt
echo "k=$K id=$ID injected_create=$INJ injected_update=$INJU $UP"
[ "$INJ" -ge 1 ] || exit 3
exit 0
