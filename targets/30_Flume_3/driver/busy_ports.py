#!/usr/bin/env python3
"""30_Flume_3 (FLUME-2905) port holder, inside the target container: busy_ports.py PIDFILE PORT [PORT ...]
Binds and listens on 127.0.0.1:<PORT> for every port given and then sleeps forever: an unrelated process that already uses the ports the netcat sources
are configured on (the issue's own condition: "Address already in use"). Writes its pid to PIDFILE once all ports are bound. Never accepts."""
import os
import socket
import sys
import time

pidfile, ports = sys.argv[1], [int(p) for p in sys.argv[2:]]
socks = []
for p in ports:
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.bind(("127.0.0.1", p))
    s.listen(5)
    socks.append(s)
with open(pidfile + ".tmp", "w") as f:
    f.write(str(os.getpid()))
os.replace(pidfile + ".tmp", pidfile)
while True:
    time.sleep(3600)
