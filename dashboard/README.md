# Dashboard voor de testresultaten

Een kleine webpagina die de map `scripts/resultaten/` uitleest en laat zien:

- **Samenvatting** per variant (V0–V5) en scenario (S1/S2): verloren blokken, RPO, langste bevriezing en schrijfsnelheid, gemiddeld over de herhalingen.
- **Grafieken**: RPO bij S1 en bevriezing bij S2 per variant.
- **Eén run in detail**: blokken per seconde, met de kill gemarkeerd.
- **Alle runs** in één tabel.
- **Detectie- en resynctijd** (deelvraag 5 en S2), **fio** (deelvraag 4) en **resources** (CPU, geheugen).
- **Bestanden bekijken**: elk log-, fio- en resourcebestand openen en downloaden.
- **Exporteren**: alles als ZIP (met berekende CSV's), per variant, per run, en de samenvatting, alle runs, fio en resources als CSV (puntkomma-gescheiden, opent in Excel).
- **Uitleg**: de opstelling, wat één test doet, V0 t/m V5, S1/S2, wat er per deelvraag gemeten wordt, begrippen en de opdrachten.

Navigeren gaat via het **menu** (☰ linksboven): Overzicht, Run in detail, Alle runs, Snelheid en resources, Bestanden, Exporteren en Uitleg.

De server leest alleen (de map is read-only gemount) en rekent niets uit: dat doet je browser.
Hij is beperkt tot 0,25 CPU en 128 MB, zodat hij de logger niet stoort.
**Open het dashboard niet tijdens een run**, alleen ertussen: de logger meet tijden.

## Lokaal testen op je laptop (met demodata)

```bash
cd dashboard
python3 maak-demo.py                       # maakt demo-resultaten/ (nepdata, staat in .gitignore)
RESULTATEN=./demo-resultaten docker compose up --build
```
Open http://localhost:8080. Stoppen met Ctrl+C.

Zonder Docker kan het ook: `DATA_DIR=demo-resultaten python3 server.py`.
Of open `index.html` direct en kies met **Map kiezen** een map `resultaten`.

## Op de logger met Cloudflare Tunnel

1. Docker installeren (eenmalig):
   ```bash
   sudo apt update && sudo apt install -y docker.io docker-compose-v2
   sudo usermod -aG docker $USER   # daarna opnieuw inloggen
   ```
2. In Cloudflare **Zero Trust → Networks → Tunnels → Create tunnel** (Cloudflared, Docker).
   Kopieer de token. Voeg een **Public hostname** toe, bijvoorbeeld `testlab.bunkhosting.nl`,
   met service `http://dashboard:8080`.
3. Zet er **Cloudflare Access** voor (net als bij Brix), zodat alleen jij erbij kunt.
4. Starten:
   ```bash
   cd ~/bunk-test/dashboard
   cp .env.example .env && nano .env        # TUNNEL_TOKEN invullen
   mkdir -p ../scripts/resultaten
   docker compose --profile tunnel up -d --build
   ```
Bijwerken na `git pull`: `docker compose --profile tunnel up -d --build`.

## Welke bestanden het dashboard leest

Gebruik je `scripts/bunk.sh`, dan komt alles vanzelf goed: dat script haalt verify, statuslog,
fio en de resource-logs van de nodes en zet ze op de juiste plek.

| Bestand | Waar | Wat je in het dashboard ziet |
|---|---|---|
| `acks.csv`, `kill-tijd.txt` | `resultaten/<V>-<S>-r<n>/` | blokken, snelheid, bevriezing, blokken per seconde |
| `verify.txt` | zelfde run-map | verloren blokken en RPO (S1) |
| `status.log` | zelfde run-map | detectietijd (deelvraag 5): eerste verandering van de DRBD-verbindingsstatus (cs:) of de Ceph-gezondheid na de kill. ZFS meldt zelf geen uitval, dus daar blijft het leeg. |
| `resync-s.txt`, `failover-s.txt` | zelfde run-map | resynctijd (S2) en failovertijd (S1) |
| `fio-<V>.json` | `resultaten/fio/` | IOPS, doorvoer en latency (schrijven + fsync opgeteld) |
| `res-<V>-<node>.log` | `resultaten/resources/` | CPU en geheugen; de eerste vmstat-regel (gemiddelde sinds opstarten) telt niet mee |

Onder **Bestanden bekijken** kun je elk bestand openen, ook `bunk.log`, `logger.txt` en `writer.txt`.
Bij **Eén run in detail** staan knoppen naar de bestanden van die run.
