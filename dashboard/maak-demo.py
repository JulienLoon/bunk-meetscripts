#!/usr/bin/env python3
"""Maakt nepresultaten in demo-resultaten/ om het dashboard lokaal te testen.
Dit zijn GEEN echte metingen."""
import json, os, random
random.seed(1)
UIT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "demo-resultaten")
# variant: (blokken/s, verlies S1 in blokken, bevriezing S2 in s)
PROFIEL = {"V0": (900, 0, 0), "V1": (420, 0, 0.8), "V2": (780, 35, 0.2), "V3": (850, 2600, 0.05), "V4": (260, 0, 22)}
t_start = 1796900000.0
for v, (bps, verlies, freeze) in PROFIEL.items():
    for s in ("S1", "S2"):
        if v == "V0" and s == "S2":
            continue
        for h in (1, 2, 3):
            d = os.path.join(UIT, f"{v}-{s}-r{h}"); os.makedirs(d, exist_ok=True)
            t, seq, regels = t_start, 0, []
            kill = t_start + 30
            eind = kill if s == "S1" else kill + 60
            while t < eind:
                t += random.expovariate(bps * random.uniform(0.9, 1.1))
                if s == "S2" and kill < t < kill + 0.05:
                    t += freeze * random.uniform(0.8, 1.2)
                regels.append(f"{seq},{t:.6f}"); seq += 1
            open(os.path.join(d, "acks.csv"), "w").write("\n".join(regels) + "\n")
            open(os.path.join(d, "kill-tijd.txt"), "w").write(f"{kill:.9f}\n")
            open(os.path.join(d, "logger.txt"), "w").write("wacht op writer op poort 9000\n" + ("60 s geen data: writer of node is weg\n" if s == "S1" else "") + "logger gestopt\n")
            open(os.path.join(d, "writer.txt"), "w").write(f"run-id 123, max 2621440 blokken\n")
            open(os.path.join(d, "bunk.log"), "w").write(f"== {v}, {s}, herhaling {h} (DEMO, nepdata)\n1/5 Controle vooraf ... ok\n2/5 statuslog gestart\n3/5 uitvaltest\n4/5 herstel en verify\n5/5 klaar\n")
            # statuslog (deelvraag 5), resync en failover, zoals bunk.sh ze opslaat
            detect = {"V1": 6, "V2": 6, "V4": 21}.get(v)
            if detect:
                st = []
                for k in range(int(kill - t_start) - 5, int(max(eind, kill + 40) - t_start) + 1):
                    ts = t_start + k
                    na = ts > kill + detect * random.uniform(0.8, 1.2)
                    if v in ("V1", "V2"):
                        cs = ("WFConnection ro:Primary/Unknown ds:UpToDate/DUnknown" if na else "Connected ro:Primary/Secondary ds:UpToDate/UpToDate")
                        st.append(f"{ts:.6f} version: 8.4.11 0: cs:{cs} C r----- ns:{k*900} nr:0 dw:{k*900}")
                    else:
                        st.append(f"{ts:.6f} " + ("HEALTH_WARN 1 osds down; Degraded data redundancy" if na else "HEALTH_OK"))
                open(os.path.join(d, "status.log"), "w").write("\n".join(st) + "\n")
            if s == "S2" and v != "V0":
                open(os.path.join(d, "resync-s.txt"), "w").write(f"{ {'V1': 14, 'V2': 12, 'V3': 55, 'V4': 95}[v] * random.uniform(0.8, 1.2):.0f}\n")
            if s == "S1" and v in ("V1", "V2", "V4"):
                open(os.path.join(d, "failover-s.txt"), "w").write(f"{random.randint(1, 4)}\n")
            if s == "S1":
                laatste = seq - 1
                aanw = max(-1, laatste - int(verlies * random.uniform(0.7, 1.3)))
                open(os.path.join(d, "verify.txt"), "w").write(
                    f"run-id:            123\nlaatst bevestigd:  {laatste}\nlaatst aanwezig:   {aanw}\nverloren blokken:  {laatste - aanw}\n")
            t_start += 200
fio_dir = os.path.join(UIT, "fio"); os.makedirs(fio_dir, exist_ok=True)
for v, (bps, _, _) in PROFIEL.items():
    jobs = [
        {"jobname": "latency-4k", "write": {"iops": bps, "bw": bps * 4, "lat_ns": {"mean": 1e9 / bps}, "clat_ns": {"percentile": {"99.000000": 3e9 / bps}}},
         "sync": {"lat_ns": {"mean": 5e8 / bps, "percentile": {"99.000000": 2e9 / bps}}}},
        {"jobname": "iops-4k", "write": {"iops": bps * 6, "bw": bps * 24, "lat_ns": {"mean": 1e9 / bps / 4}, "clat_ns": {"percentile": {"99.000000": 1e9 / bps}}}},
        {"jobname": "doorvoer-1m", "write": {"iops": bps / 8, "bw": bps * 160, "lat_ns": {"mean": 5e6}, "clat_ns": {"percentile": {"99.000000": 2e7}}}},
    ]
    json.dump({"fio version": "fio-3.36", "jobs": jobs}, open(os.path.join(fio_dir, f"fio-{v}.json"), "w"), indent=1)
res_dir = os.path.join(UIT, "resources"); os.makedirs(res_dir, exist_ok=True)
for v, cpu in (("V1", 25), ("V3", 15), ("V4", 70)):
    kop = "--procs-- -----------------------memory---------------------- ---swap-- -----io---- -system-- -------cpu------- -----timestamp-----\n"
    kop += "   r    b         swpd         free         buff        cache   si   so    bi    bo   in   cs  us  sy  id  wa  st  gu                 CET\n"
    rijen = []
    for i in range(60):
        b = max(0, min(100, int(random.gauss(cpu, 8))))
        rijen.append(f"   1    0            0      {random.randint(3000000, 4000000)}        50000       800000    0    0     0  {random.randint(1000, 9000)}  900 1500  {b//2:2d}  {b - b//2:2d}  {100 - b:2d}   3   0   0 2026-12-10 14:{i // 60:02d}:{i % 60:02d}")
    open(os.path.join(res_dir, f"res-{v}-node1.log"), "w").write(kop + "\n".join(rijen) + "\n")
print("demo-resultaten aangemaakt in", UIT)
