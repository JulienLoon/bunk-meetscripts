#!/usr/bin/env python3
"""Bunk-testlab dashboard: een kleine, alleen-lezen webserver voor de map resultaten.

Geeft drie dingen:
  /            de pagina (index.html)
  /api/files   een lijst van alle .csv/.txt/.json/.log-bestanden in de map
  /data/<pad>  de inhoud van zo'n bestand
Alle berekeningen gebeuren in de browser, dus de server doet bijna niets en
belast de logger niet. Hij schrijft nooit iets weg.
"""
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlparse

DATA = os.path.realpath(os.environ.get("DATA_DIR", "/data"))
WEB = os.path.dirname(os.path.abspath(__file__))
PORT = int(os.environ.get("PORT", "8080"))
EXT = (".csv", ".txt", ".json", ".log")
MAX_BYTES = 50 * 1024 * 1024


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):  # stil: geen log per verzoek
        pass

    def send(self, code, body, ctype):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        pad = urlparse(self.path).path
        if pad in ("/", "/index.html"):
            with open(os.path.join(WEB, "index.html"), "rb") as f:
                return self.send(200, f.read(), "text/html; charset=utf-8")
        if pad in ("/chart.umd.min.js", "/jszip.min.js"):
            with open(os.path.join(WEB, pad[1:]), "rb") as f:
                return self.send(200, f.read(), "text/javascript; charset=utf-8")
        if pad == "/healthz":
            return self.send(200, b"ok", "text/plain")
        if pad == "/api/files":
            bestanden = []
            for root, _, namen in os.walk(DATA):
                for naam in namen:
                    if naam.endswith(EXT):
                        rel = os.path.relpath(os.path.join(root, naam), DATA)
                        bestanden.append(rel.replace(os.sep, "/"))
            return self.send(200, json.dumps(sorted(bestanden)).encode(), "application/json")
        if pad.startswith("/data/"):
            vol = os.path.realpath(os.path.join(DATA, unquote(pad[len("/data/"):])))
            if (not vol.startswith(DATA + os.sep) or not vol.endswith(EXT)
                    or not os.path.isfile(vol)):
                return self.send(404, b"niet gevonden", "text/plain")
            if os.path.getsize(vol) > MAX_BYTES:
                return self.send(413, b"bestand te groot", "text/plain")
            with open(vol, "rb") as f:
                return self.send(200, f.read(), "text/plain; charset=utf-8")
        return self.send(404, b"niet gevonden", "text/plain")


if __name__ == "__main__":
    print(f"dashboard op poort {PORT}, leest {DATA}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
