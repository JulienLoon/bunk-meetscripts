#!/usr/bin/env python3
"""Draait op een machine BUITEN de nodes. Schrijft elk bevestigd nummer
met tijdstempel weg. Gebruik: logger.py <uitvoerbestand> [poort] [stilte-s]
Stopt na [stilte-s] seconden zonder data (standaard 60): lang genoeg om een
bevriezing bij S2 (bijv. Ceph die een OSD down markeert) mee te meten."""
import socket, struct, sys, time

uit = open(sys.argv[1], "w", buffering=1)  # leeg bij start, regelgebufferd: niets blijft hangen
port = int(sys.argv[2]) if len(sys.argv) > 2 else 9000
stilte = float(sys.argv[3]) if len(sys.argv) > 3 else 60
srv = socket.socket()
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("0.0.0.0", port)); srv.listen(1)
print(f"wacht op writer op poort {port}")
conn, addr = srv.accept()
conn.settimeout(stilte)  # bij een harde stop komt er geen nette afsluiting
rest = b""
while True:
    try:
        data = conn.recv(65536)
    except socket.timeout:
        print(f"{stilte:.0f} s geen data: writer of node is weg"); break
    if not data:
        break
    rest += data
    while len(rest) >= 8:
        (seq,) = struct.unpack("!Q", rest[:8]); rest = rest[8:]
        uit.write(f"{seq},{time.time():.6f}\n")
print("logger gestopt")
