#!/usr/bin/env python3
"""Draait op een machine BUITEN de nodes. Schrijft elk bevestigd nummer
met tijdstempel weg. Gebruik: logger.py <uitvoerbestand> [poort]"""
import socket, struct, sys, time

uit = open(sys.argv[1], "a", buffering=1)  # regelgebufferd: niets blijft hangen
port = int(sys.argv[2]) if len(sys.argv) > 2 else 9000
srv = socket.socket()
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("0.0.0.0", port)); srv.listen(1)
print(f"wacht op writer op poort {port}")
conn, addr = srv.accept()
conn.settimeout(5)  # bij een harde stop komt er geen nette afsluiting
rest = b""
while True:
    try:
        data = conn.recv(65536)
    except socket.timeout:
        print("5 s geen data: writer of node is weg"); break
    if not data:
        break
    rest += data
    while len(rest) >= 8:
        (seq,) = struct.unpack("!Q", rest[:8]); rest = rest[8:]
        uit.write(f"{seq},{time.time():.6f}\n")
print("logger gestopt")
