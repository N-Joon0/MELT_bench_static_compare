#!/bin/bash
# Runs after sc.py fetch has extracted zookeeper-3.4.14 (SC only, not in MELT_bench). Moves the contrib fat jar out of the distribution tree to /pristine/jar_orig/:
# zookeeper-contrib/zookeeper-contrib-fatjar/zookeeper-3.4.14-fatjar.jar is a malformed zip (overlapping entries, LICENSE.txt), which Python's zipfile refuses to read
# ("Overlapped entries ... possible zip bomb"), so sc_build.py stopped when it tried to swap the rebuilt QuorumCnxManager classes into it (2026-12-31). The fat jar is a
# contrib tool: it is not on the class path of the server (bin/zkServer.sh: lib/*.jar and zookeeper-3.4.14.jar), so the run is unchanged.
set -eu
D=/pristine/zookeeper-3.4.14
F="$D/zookeeper-contrib/zookeeper-contrib-fatjar/zookeeper-3.4.14-fatjar.jar"
[ -d "$D/lib" ] || { echo "fetch.sh: $D missing (run sc.py fetch first)" >&2; exit 1; }
mkdir -p /pristine/jar_orig
if [ -f "$F" ]; then mv "$F" /pristine/jar_orig/; echo "moved $(basename "$F") to /pristine/jar_orig/"; else echo "fat jar already moved"; fi
echo "fetch.sh done"
