"""Stand-in OAuth2 identity provider of 23_StarRocks (the survey's scripts_mine/idp.py, port as argument): runs inside the container next to the FE, started by boot.sh.
POST /token (the token endpoint that OAuth2Action.getToken calls with a new java.net.http.HttpClient) answers a JSON body with access_token and id_token;
GET /jwks answers an empty key set. There is no real identity provider in the setup; the id_token is not a valid JWT, so the FE answers the callback page with
"Failed" after getToken has run (the leak happens in getToken, before the token is verified). HTTP/1.0 server: every connection is closed after one answer."""
import http.server
import json
import sys


class H(http.server.BaseHTTPRequestHandler):
    def _send(self, body):
        b = json.dumps(body).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_POST(self):
        n = int(self.headers.get('Content-Length') or 0)
        self.rfile.read(n)
        self._send({"access_token": "at", "id_token": "aGVhZGVy.cGF5bG9hZA.c2ln", "token_type": "Bearer"})

    def do_GET(self):
        self._send({"keys": []})

    def log_message(self, *a):
        pass


port = int(sys.argv[1]) if len(sys.argv) > 1 else 9100
http.server.ThreadingHTTPServer(('127.0.0.1', port), H).serve_forever()
