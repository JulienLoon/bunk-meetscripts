#!/usr/bin/env python3
"""Draait op de overlevende node na de failover (als root). Leest het
apparaat zonder cache en zoekt het hoogste aaneengesloten nummer van de
LAATSTE run (run-ID uit blok 0). Gebruik: sudo verify.py <apparaat> <laatst-bevestigd>"""
import mmap, os, struct, sys

dev, acked = sys.argv[1], int(sys.argv[2])
BLOCK, MAGIC = 4096, b"BUNKTEST"
fd = os.open(dev, os.O_RDONLY | os.O_DIRECT)   # geen page cache: echt van schijf
buf = mmap.mmap(-1, BLOCK)
run_id, laatste, i = None, -1, 0
while True:
    if os.preadv(fd, [buf], i * BLOCK) < 32:
        break
    blok = bytes(buf[:32])
    if blok[:8] != MAGIC:
        break
    rid, seq, _ = struct.unpack("!QQQ", blok[8:32])
    if run_id is None:
        run_id = rid
    if rid != run_id or seq != i:
        break
    laatste, i = seq, i + 1
print(f"run-id:            {run_id}")
print(f"laatst bevestigd:  {acked}")
print(f"laatst aanwezig:   {laatste}")
print(f"verloren blokken:  {max(0, acked - laatste)}")
