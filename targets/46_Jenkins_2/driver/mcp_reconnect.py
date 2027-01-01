"""Leak trigger of 46_Jenkins_2 (mcp-server plugin 0.217, PR 279): an MCP client that reconnects. initialize + notifications/initialized open a session; the client then opens the listening
stream (GET, text/event-stream) twice for the same Mcp-Session-Id and closes both sockets without a DELETE. The plugin's SDK replaces the first stream without closing it: its server-side socket stays
in CLOSE_WAIT for good; the second stream is closed by the 30 s keepalive. One leaked socket fd per trigger.
Client of the sidecar_py adapter (scripts/gen/adapters/sidecar_py.py). The Jenkins of the target runs without security; a POST needs an Authorization header (any value) or a crumb.
out (integrity capture, gen_proc --capture, docs/S29): the status and body of the initialize answer and of notifications/initialized (both bodies were already read), then
what each GET stream has delivered by the moment the client closes it, read with MSG_PEEK | MSG_DONTWAIT: the bytes stay in the receive buffer, so close() behaves as
before (unread data: RST), nothing more is sent and there is no extra wait."""
import base64
import http.client
import json
import socket
import time

PEEK = socket.MSG_PEEK | socket.MSG_DONTWAIT


class Client:
    def __init__(self, ctx):
        self.host = ctx.host
        self.port = int(ctx.spec.get("port", ctx.port or 8080))
        self.path = ctx.spec.get("path", "/mcp-server/mcp")
        self.timeout = min(float(ctx.timeout), 20.0)
        self.pause = float(ctx.spec.get("pause_s", 0.5))
        self.auth = "Basic " + base64.b64encode(b"admin:x").decode()

    def _post(self, body, sid=None):
        c = http.client.HTTPConnection(self.host, self.port, timeout=self.timeout)
        h = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream", "Authorization": self.auth, "MCP-Protocol-Version": "2025-06-18"}
        if sid:
            h["Mcp-Session-Id"] = sid
        c.request("POST", self.path, body=json.dumps(body), headers=h)
        r = c.getresponse()
        body = r.read()
        sid2 = r.getheader("Mcp-Session-Id")
        c.close()
        return r.status, sid2, body

    def _stream(self, sid):
        s = socket.create_connection((self.host, self.port), timeout=self.timeout)
        s.sendall(("GET %s HTTP/1.1\r\nHost: %s\r\nAccept: text/event-stream\r\nAuthorization: %s\r\nMcp-Session-Id: %s\r\nMCP-Protocol-Version: 2025-06-18\r\n\r\n"
                   % (self.path, self.host, self.auth, sid)).encode())
        return s

    def setup(self):
        pass

    @staticmethod
    def _peek(s):
        try:
            s.settimeout(0.0)                                 # no poll before recv: a socket with a timeout would wait for data first
            return s.recv(65536, PEEK)
        except (BlockingIOError, InterruptedError):
            return b""
        except OSError as e:
            return f"<{type(e).__name__}>".encode()

    def send(self, unique):
        st, sid, b0 = self._post({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                              "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}}})
        if st != 200 or not sid:
            return {"status": st if st != 200 else 500, "nbytes": 0, "out": b"initialize %d\n" % st + b0}
        st1, _, b1 = self._post({"jsonrpc": "2.0", "method": "notifications/initialized"}, sid)
        s1 = self._stream(sid)
        time.sleep(self.pause)
        s2 = self._stream(sid)
        arr = time.time_ns()                                  # the second stream replaces the first one on the server
        time.sleep(self.pause)
        p1, p2 = self._peek(s1), self._peek(s2)
        s1.close()                                            # the client leaves without DELETE
        s2.close()
        out = b"initialize %d\n%s\ninitialized %d\n%s\nstream1\n%s\nstream2\n%s" % (st, b0, st1, b1, p1, p2)
        return {"status": 200, "nbytes": 0, "arr_ns": arr, "out": out}
