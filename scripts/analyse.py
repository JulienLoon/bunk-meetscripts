#!/usr/bin/env python3
"""Draait op de logger. Haalt meer uit acks.csv dan alleen het laatste nummer.
Gebruik: analyse.py <acks.csv> [laatst aanwezig|-] [kill-tijd.txt]
Geeft: aantal blokken, schrijfsnelheid, langste bevriezing (S2: hoe lang
schrijven stilstaat als een replica wegvalt) en, met 'laatst aanwezig' uit
verify.py, het dataverlies in blokken en seconden (RPO).
Schrijft ook per-seconde.csv naast acks.csv (blokken per seconde)."""
import os, sys
from collections import Counter

rijen = []
for regel in open(sys.argv[1]):
    if regel.strip():
        s, t = regel.strip().split(",")
        rijen.append((int(s), float(t)))
if not rijen:
    sys.exit("acks.csv is leeg: er is niets bevestigd")
aanwezig = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] != "-" else None
kill = float(open(sys.argv[3]).read().strip()) if len(sys.argv) > 3 else None

t0, t_eind, laatste = rijen[0][1], rijen[-1][1], rijen[-1][0]
duur = t_eind - t0
print(f"blokken bevestigd:   {len(rijen)} (laatste nummer {laatste})")
if duur > 0:
    bps = len(rijen) / duur
    print(f"schrijfduur:         {duur:.1f} s, gemiddeld {bps:.0f} blokken/s ({bps * 4 / 1024:.2f} MiB/s)")

# blokken per seconde, ook naar een CSV voor een grafiek
per = Counter(int(t - t0) for _, t in rijen)
reeks = [per.get(i, 0) for i in range(int(duur) + 1)]
print(f"per seconde:         min {min(reeks)}, max {max(reeks)} blokken")
uit = os.path.join(os.path.dirname(os.path.abspath(sys.argv[1])), "per-seconde.csv")
with open(uit, "w") as f:
    f.write("seconde,blokken\n")
    for i, n in enumerate(reeks):
        f.write(f"{i},{n}\n")

# langste gat tussen twee bevestigingen = bevriezing
if len(rijen) > 1:
    gat, na_seq, na_t = max((rijen[i][1] - rijen[i - 1][1], rijen[i - 1][0], rijen[i - 1][1])
                            for i in range(1, len(rijen)))
    rel = f", {na_t - kill:+.1f} s t.o.v. de kill" if kill else ""
    print(f"langste bevriezing:  {gat * 1000:.0f} ms (na blok {na_seq}{rel})")
if kill:
    na = [t for _, t in rijen if t > kill]
    if na:
        print(f"na de kill:          nog {len(na)} blokken bevestigd, laatste {na[-1] - kill:.1f} s na de kill")
    else:
        print("na de kill:          geen blokken meer bevestigd")

# dataverlies (RPO)
if aanwezig is not None:
    a = int(aanwezig)
    tijden = dict(rijen)
    if a >= laatste:
        print("verloren:            0 blokken, RPO 0 s")
    elif a < 0 or a not in tijden:
        print(f"verloren:            alles ({laatste + 1} blokken), RPO {t_eind - t0:.2f} s")
    else:
        print(f"verloren:            {laatste - a} blokken, RPO {t_eind - tijden[a]:.3f} s")
print(f"grafiekdata:         {uit}")
