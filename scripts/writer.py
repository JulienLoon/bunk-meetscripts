#!/usr/bin/env python3
"""Schrijft genummerde blokken van 4 KiB naar een blokapparaat en meldt
elk BEVESTIGD nummer via TCP aan de logger (een machine buiten de nodes).
Elk blok draagt een run-ID, zodat oude blokken van een vorige run nooit
meetellen. Draaien als root.
Gebruik: sudo writer.py <apparaat> <logger-ip> [poort] [seconden]"""
import mmap, os, socket, struct, sys, time

dev, host = sys.argv[1], sys.argv[2]
port = int(sys.argv[3]) if len(sys.argv) > 3 else 9000
duur = float(sys.argv[4]) if len(sys.argv) > 4 else 3600
BLOCK, MAGIC = 4096, b"BUNKTEST"
run_id = time.time_ns()

fd = os.open(dev, os.O_WRONLY | os.O_DIRECT | os.O_SYNC)
max_blocks = os.lseek(fd, 0, os.SEEK_END) // BLOCK
buf = mmap.mmap(-1, BLOCK)  # pagina-uitgelijnd, nodig voor O_DIRECT
sock = socket.create_connection((host, port), timeout=10)
sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
print(f"run-id {run_id}, max {max_blocks} blokken", flush=True)

eind, seq = time.time() + duur, 0
while time.time() < eind and seq < max_blocks:
    buf.seek(0)
    buf.write(MAGIC + struct.pack("!QQQ", run_id, seq, time.time_ns()))
    os.pwrite(fd, buf, seq * BLOCK)          # keert pas terug na bevestiging
    sock.sendall(struct.pack("!Q", seq))      # nu pas melden: bevestigd
    seq += 1
print(f"klaar: {seq} blokken geschreven", flush=True)
