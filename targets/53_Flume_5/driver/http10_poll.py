"""Leak trigger of 53_Flume_5 (Flume 1.4.0, FLUME-2208): one HTTP/1.0 GET of the monitoring endpoint (the survey's `curl --http1.0 http://127.0.0.1:34545/metrics`) as a raw socket
client: send the request, read the response until the server ends it, close. With HTTP/1.0 the Jetty 6 bio SocketConnector of HTTPMetricsServer keeps its accepted socket open.
Client of the sidecar_py adapter (scripts/gen/adapters/sidecar_py.py).
out = the whole response as read (status line, headers, body) for the integrity capture (gen_proc --capture, docs/S29); the client reads exactly what it read before,
so the bytes sent, their order and the timing are unchanged."""
import socket
import time


class Client:
    def __init__(self, ctx):
        self.host = ctx.host
        self.port = int(ctx.spec.get("port", 34545))
        self.path = ctx.spec.get("path", "/metrics")
        self.timeout = min(float(ctx.timeout), 20.0)

    def send(self, unique):
        s = socket.create_connection((self.host, self.port), timeout=self.timeout)
        try:
            s.sendall(f"GET {self.path} HTTP/1.0\r\nHost: {self.host}:{self.port}\r\nAccept: */*\r\n\r\n".encode())
            buf = b""
            while True:
                d = s.recv(65536)
                if not d:
                    break
                buf += d
                # Jetty answers with Content-Length or closes; stop once the whole body is in
                h, sep, body = buf.partition(b"\r\n\r\n")
                if sep:
                    cl = [l for l in h.split(b"\r\n") if l.lower().startswith(b"content-length:")]
                    if cl and len(body) >= int(cl[0].split(b":")[1]):
                        break
            arr = time.time_ns()
        finally:
            s.close()
        try:
            status = int(buf.split(b" ", 2)[1])
        except Exception:
            status = 500
        return {"status": status, "nbytes": len(buf), "arr_ns": arr, "out": buf}
