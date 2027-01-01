"""Leak trigger of 28_Kafka (KAFKA-6529, Kafka 1.0.0): one TCP connection that sends many pipelined ProduceRequests (v3, acks=1, empty topic list), waits a
moment and closes with SO_LINGER 0 (RST), so that the broker has received requests staged when its write to the closed connection fails. The broker's
Selector then keeps the channel in closingChannels and never closes its socket: one leaked socket fd per trigger.
Client of the sidecar_py adapter (scripts/gen/adapters/sidecar_py.py): class Client(ctx) with setup(), send(unique), teardown()."""
import socket
import struct
import time


def _request(corr):
    cid = b"trig"
    hdr = struct.pack(">hhih", 0, 3, corr, len(cid)) + cid                 # api key 0 (Produce), version 3, correlation id, client id
    body = struct.pack(">hhii", -1, 1, 10000, 0)                           # transactional_id = null, acks = 1, timeout = 10000, topic_data = []
    p = hdr + body
    return struct.pack(">i", len(p)) + p


class Client:
    def __init__(self, ctx):
        spec = ctx.spec
        self.host = ctx.host
        self.port = int(spec.get("port", ctx.port or 9092))
        self.requests = int(spec.get("requests", 300))
        self.delay = float(spec.get("delay_ms", 30)) / 1000.0
        self.timeout = float(ctx.timeout)
        self.payload = b"".join(_request(i) for i in range(self.requests))

    def setup(self):
        pass

    def send(self, unique):
        try:
            s = socket.create_connection((self.host, self.port), timeout=self.timeout)
            s.sendall(self.payload)
            arr = time.time_ns()                                           # the leak-causing requests are on the wire
            time.sleep(self.delay)
            s.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
            s.close()
            return {"status": 200, "nbytes": 0, "arr_ns": arr}
        except Exception as e:
            return {"exc": type(e).__name__}

    def teardown(self):
        pass
