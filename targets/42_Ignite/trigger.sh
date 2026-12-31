#!/bin/bash
# 42_Ignite (IGNITE-9657), inside the container: trigger.sh ; one trigger = one join-retry period of the node (reconnectDelay, 2 s, shipped default).
# The leak is periodic (no client call reaches it): the condition is in the node's own config (boot.sh: TcpDiscoveryVmIpFinder lists only unresolvable hosts), and
# ServerImpl.sendJoinRequestMessage retries every reconnectDelay forever; every round leaks the socket(s) of its attempts on the unresolvable address.
# Ignite logs nothing per round at INFO (the "Failed to resolve address" warning is throttled by LT to one line per 5 min), so the trigger only waits one period:
# exit 0 after 2 s while the node runs, exit 1 when the node process is gone. The same trigger works unchanged with the upstream fix (the loop keeps running).
set -u
PAT='org.apache.ignite.startup.cmdline.CommandLineStartup'
alive() { [ -n "$(ps -eo pid,args | awk -v p="$PAT" 'index($0, p) && /java/ && !/awk/ {print $1}')" ]; }
alive || { echo "trigger: ignite node not running" >&2; exit 1; }
sleep 2
alive || { echo "trigger: ignite node gone during the period" >&2; exit 1; }
exit 0
