#!/bin/bash
# 31_Accumulo prepare (inside the container, after the health check, before any trigger): create the ACCUMULO-4317 condition once.
# boot.sh started NT tablet servers under the names ts1.local .. tsNT.local (alias lines in the CONTAINER's /etc/hosts, needed for their own bind); they are registered in
# ZooKeeper under these names. This script removes the alias lines from the container's /etc/hosts (in place: docker bind mount), the issue's condition: host names stored in
# ZooKeeper that the Master cannot resolve (the reporter's workaround was to add them to /etc/hosts). The tablet servers keep running and keep their ZooKeeper locks.
# After the Master's JVM DNS cache (30 s) every status call to a tsK fails in TTimeoutTransport.create with UnknownHostException and leaks one SocketChannel; so does the
# halt attempt after every 4th failure (unless the Master still holds a pooled connection to that server, then the halt reaches it and it exits) and, when the balancer
# had placed a metadata tablet on a tsK, the Metadata Tablets watcher's re-assignment of that tablet to another tsK (about 1 per s, the reporter's own stack trace).
# Waits until the first NT "Failed to open transport to tsK.local" lines (= NT leak events) are in this boot's Master log.
set -u
NT=$(cat /work/run/nt)
ML="/logs/master_$(hostname).log"
[ -f "$ML" ] || { echo "prepare: master log $ML missing" >&2; exit 1; }
grep -Eq '[[:space:]]ts[0-9]+\.local$' /etc/hosts || { echo "prepare: no tsK.local alias in /etc/hosts (boot.sh writes them)" >&2; exit 1; }
N0=$(grep -Ec 'Failed to open transport to ts[0-9]+\.local' "$ML")
cat /work/run/hosts.nolocal > /etc/hosts
grep -Eq '[[:space:]]ts[0-9]+\.local$' /etc/hosts && { echo "prepare: alias lines still in /etc/hosts" >&2; exit 1; }
for i in $(seq 1 180); do
  n=$(grep -Ec 'Failed to open transport to ts[0-9]+\.local' "$ML")
  [ $((n - N0)) -ge "$NT" ] && { echo "prepare done: aliases removed, $((n - N0)) failed transports to tsK after $((i / 2)) s, NT=$NT"; exit 0; }
  sleep 0.5
done
echo "prepare: only $(( $(grep -Ec 'Failed to open transport to ts[0-9]+\.local' "$ML") - N0 )) failed transports to tsK within 90 s" >&2
exit 1
