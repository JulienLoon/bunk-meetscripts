#!/usr/bin/env python3
"""Draait op de overlevende node na de failover (als root). Leest het
apparaat zonder cache en zoekt het hoogste aaneengesloten nummer van de
LAATSTE run (run-ID uit blok 0). Gebruik: sudo verify.py <apparaat> <laatst-bevestigd> [run-id van de writer]
Met de run-id van de writer telt alleen data van DEZE run: staat er nog data van
een eerdere run op de schijf (bijv. een oudere snapshot), dan is niets van deze run aanwezig."""
import mmap, os, struct, sys

dev, acked = sys.argv[1], int(sys.argv[2])
verwacht = int(sys.argv[3]) if len(sys.argv) > 3 else None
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
if verwacht is not None and run_id != verwacht:
    print(f"run-id op schijf:  {run_id} (een andere run; van deze run is niets aanwezig)")
    run_id, laatste = verwacht, -1
print(f"run-id:            {run_id}")
print(f"laatst bevestigd:  {acked}")
print(f"laatst aanwezig:   {laatste}")
print(f"verloren blokken:  {max(0, acked - laatste)}")
