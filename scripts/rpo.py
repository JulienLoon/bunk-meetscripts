#!/usr/bin/env python3
"""Draait op de logger-machine. Rekent het verlies in tijd (RPO) uit.
Gebruik: rpo.py <acks.csv> <laatst aanwezig nummer uit verify.py>"""
import sys
tijden = {}
for regel in open(sys.argv[1]):
    seq, t = regel.strip().split(",")
    tijden[int(seq)] = float(t)
aanwezig = int(sys.argv[2])
laatste = max(tijden)
if aanwezig >= laatste:
    print("RPO: 0 s (niets verloren)")
elif aanwezig < 0 or aanwezig not in tijden:
    print(f"RPO: alles sinds de start ({tijden[laatste] - min(tijden.values()):.2f} s)")
else:
    print(f"RPO: {tijden[laatste] - tijden[aanwezig]:.3f} s ({laatste - aanwezig} blokken)")
