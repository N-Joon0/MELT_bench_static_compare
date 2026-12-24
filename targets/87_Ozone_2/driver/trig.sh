#!/bin/bash
# 87_Ozone_2 trigger (HDDS-2487). usage: trig.sh <unique> (inside the container, as root). One container creation (`ozone scmcli create`): SCM asks the datanode to create it, the datanode writes <id>.container through
# ContainerDataYaml.createContainerFile. strace -f on the datanode fails the 4th fsync of the session with EIO (a create does 4 fsync calls, the 4th is the fsync of the .container temp file). Only one tracer
# per process: triggers are serialised with flock.
set -u
exec 9>/work/tmp/trig.lock
flock 9
. /work/tmp/env.sh
DN=$(cat /work/pids/dn.pid)
K=${1:-$$}
strace -f -p $DN -e trace=fsync -e inject=fsync:error=EIO:when=4 -o /work/tmp/strace_$K.txt > /dev/null 2>&1 &
SP=$!
sleep 2
ozone scmcli create 2>&1 | grep -v 'Picked up\|WARNING' | tail -3
sleep 1
kill $SP 2>/dev/null; wait $SP 2>/dev/null
INJ=$(grep -c INJECTED /work/tmp/strace_$K.txt)
rm -f /work/tmp/strace_$K.txt
echo "k=$K injected=$INJ"
[ "$INJ" -ge 1 ] || exit 3
exit 0
