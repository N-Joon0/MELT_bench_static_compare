"""Leak trigger of 23_StarRocks (StarRocks 3.5.21 FE, StarRocks/starrocks#73239): one OAuth2 login callback GET /api/oauth2?code=<n>&state=<connection id> on the FE
HTTP port, for a pending OAuth2 login. OAuth2Action.execute finds the connect context of the login and calls getToken, which creates a NEW java.net.http.HttpClient
per callback and POSTs to the token endpoint (the stand-in IdP of boot.sh); the client is never closed, its SelectorManager thread keeps an epoll fd and an
eventfd open until a GC clears the client (2 fds per trigger in the survey).

The pending login is the survey's scripts_mine/oauth_login.py: a raw MySQL-protocol login as user "alice" with the client plugin authentication_oauth2_client
(as the StarRocks OAuth2 JDBC plugin does). The server answers with AuthMoreData (auth url, client id, redirect url) and then waits for the browser callback
(security integration connect_wait_timeout, shipped default oauth2_connect_wait_timeout = 300 s). The login connection is held open by this client (generator
side, so its fd does not count against the FE). The id_token of the stand-in IdP is not a valid JWT, so the login never completes and the same pending login
serves every callback; before the server's wait timeout ends it (age > renew_s, default 240 s) or when it is gone, the client starts a new login, as a user would.

Result: status 200 when the callback page reached getToken (with the stand-in IdP the page then says "Failed Invalid JWS header ..." for user alice);
status 410 when the server answered "Not found connect context" (the leak path was not reached); status 503 when the page carries "Too many open files"
(getToken could not create its HttpClient: EMFILE); the HTTP status otherwise. Client of the sidecar_py adapter (scripts/gen/adapters/sidecar_py.py).
out = the callback page as read, for the integrity capture (gen_proc --capture, docs/S29); the client reads exactly what it read before, so the trigger is unchanged."""
import http.client
import socket
import struct
import time


class Client:
    def __init__(self, ctx):
        self.host = ctx.host
        self.http_port = int(ctx.spec.get("port", 8030))
        self.mysql_port = int(ctx.spec.get("mysql_port", 9030))
        self.user = ctx.spec.get("user", "alice")
        self.renew_s = float(ctx.spec.get("renew_s", 240))
        self.timeout = min(float(ctx.timeout), 20.0)
        self.login = None          # socket of the pending login
        self.conn_id = None
        self.login_t = 0.0
        self.http = None

    # ---- pending OAuth2 login (MySQL protocol) ----
    def _rd(self, s):
        h = b''
        while len(h) < 4:
            d = s.recv(4 - len(h))
            if not d:
                raise EOFError("login connection closed")
            h += d
        n = h[0] | h[1] << 8 | h[2] << 16
        p = b''
        while len(p) < n:
            d = s.recv(n - len(p))
            if not d:
                raise EOFError("login connection closed")
            p += d
        return h[3], p

    def _new_login(self):
        self._drop_login()
        s = socket.create_connection((self.host, self.mysql_port), timeout=self.timeout)
        seq, hs = self._rd(s)
        end = hs.index(b'\0', 1)
        conn_id = struct.unpack('<I', hs[end + 1:end + 5])[0]
        caps = 0x1 | 0x4 | 0x200 | 0x8000 | 0x80000
        body = struct.pack('<IIB', caps, 1 << 24, 33) + b'\0' * 23 + self.user.encode() + b'\0' + b'\x00' + b'authentication_oauth2_client\0'
        s.sendall(struct.pack('<I', len(body))[:3] + bytes([seq + 1]) + body)
        seq2, resp = self._rd(s)
        if resp[0] != 0x01:                                  # AuthMoreData with the OAuth2 urls expected
            s.close()
            raise RuntimeError(f"unexpected login reply 0x{resp[0]:02x}: {resp[:80]!r}")
        b = b'\x00'
        s.sendall(struct.pack('<I', len(b))[:3] + bytes([seq2 + 1]) + b)
        s.setblocking(False)
        self.login, self.conn_id, self.login_t = s, conn_id, time.time()

    def _login_alive(self):
        if self.login is None:
            return False
        try:
            self.login.recv(4096)
            return False                                     # EOF or a packet (error / end of the login): the login is no longer pending
        except BlockingIOError:
            return True
        except OSError:
            return False

    def _drop_login(self):
        if self.login is not None:
            try:
                self.login.close()
            except OSError:
                pass
        self.login = None

    def setup(self):
        self._new_login()

    def send(self, unique):
        if not self._login_alive() or time.time() - self.login_t > self.renew_s:
            self._new_login()
        path = f"/api/oauth2?code=c{unique}&state={self.conn_id}"
        if self.http is None:
            self.http = http.client.HTTPConnection(self.host, self.http_port, timeout=self.timeout)
        try:
            self.http.request("GET", path)
            r = self.http.getresponse()
            body = r.read()
        except Exception:
            self.http.close()
            self.http = None
            raise
        arr = time.time_ns()
        status = r.status
        if status == 200 and b"Not found connect context" in body:
            status = 410
            self._drop_login()
        elif status == 200 and b"Too many open files" in body:
            status = 503                                     # getToken failed with EMFILE (new HttpClient could not open its selector)
        return {"status": status, "nbytes": len(body), "arr_ns": arr, "out": body}

    def teardown(self):
        self._drop_login()
        if self.http is not None:
            self.http.close()
