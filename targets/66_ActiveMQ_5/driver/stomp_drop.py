"""Leak trigger of 66_ActiveMQ_5 (ActiveMQ 5.3.0, stomp+nio transport; lead R13-10): one raw STOMP client. CONNECT, wait for CONNECTED, then drop the connection with SO_LINGER 0 (RST). Every connection registers
a new SelectorWorker whose selector is never closed (StompNIOTransport.doStop only disables the selection): 1 epoll + 2 pipe (wakeup) + 1 socket fd stay open per trigger.
Client of the sidecar_py adapter (scripts/gen/adapters/sidecar_py.py).
out = the CONNECTED frame as read, for the integrity capture (gen_proc --capture, docs/S29); nothing else is read or sent, so the trigger is unchanged."""
import socket
import struct
import time


class Client:
    def __init__(self, ctx):
        self.host = ctx.host
        self.port = int(ctx.spec.get("port", 61613))
        self.timeout = min(float(ctx.timeout), 20.0)

    def setup(self):
        pass

    def send(self, unique):
        s = socket.create_connection((self.host, self.port), timeout=self.timeout)
        try:
            s.sendall(b"CONNECT\nlogin:\npasscode:\n\n\x00")
            buf = b""
            while b"\x00" not in buf:
                d = s.recv(4096)
                if not d:
                    return {"status": 500, "nbytes": len(buf)}
                buf += d
            arr = time.time_ns()
            s.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        finally:
            s.close()
        return {"status": 200, "nbytes": len(buf), "arr_ns": arr, "out": buf}
