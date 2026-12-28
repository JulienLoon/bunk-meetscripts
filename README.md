# Bunk Hosting – meetscripts testopstelling

Scripts voor het persoonlijke onderzoek naar gedeelde, gerepliceerde opslag voor Bunk Hosting.
Ze meten bij DRBD, ZFS-replicatie en Ceph hoeveel data verloren gaat als een node hard uitvalt,
hoe snel het herstel is, hoe snel er geschreven wordt en wat het kost aan CPU en geheugen.

> **Let op:** `writer.py` en `fio-jobs.fio` overschrijven het apparaat dat je opgeeft.
> Gebruik alleen de lege test-dataschijf, nooit een schijf met echte (klant)data.
> Test nooit op de productienodes van Bunk Hosting.

## Snel aan de slag: `bunk.sh`

Op de logger doet één script de hele test, inclusief het ophalen van alle data van de nodes:

```bash
cd ~/bunk-test/scripts
./bunk.sh test V1 S1 1     # DRBD protocol C, schrijfnode valt uit, herhaling 1
./bunk.sh test V1 S2 1     # DRBD protocol C, replica valt uit
./bunk.sh fio V1           # snelheid + CPU/geheugen
./bunk.sh check V1         # staat alles klaar voor DRBD? (doen test en fio ook zelf)
./bunk.sh overzicht        # welke runs zijn al gedaan
```

`bunk.sh test` doet achter elkaar:

1. **Controle vooraf**: zijn de nodes bereikbaar, bestaat het testapparaat, is de replicatie in orde?
2. **`statuslog.sh` starten** op de node die blijft staan (deelvraag 5).
3. **`run-test.sh`**: schrijven, node hard uit, bevestigde nummers opslaan.
4. **S1**: failover op de overlevende node (vraagt eerst om bevestiging), daarna `verify.py` → `verify.txt`.
   **S2**: vraagt je de replica weer te starten in Educloud en meet hoe lang de resync duurt → `resync-s.txt`.
5. **Ophalen en analyseren**: `status.log` van de node halen, `analyse.py` draaien → `analyse.txt`.
   Aan het eind staat welke stappen je nodig hebt om terug te gaan naar de begintoestand.

Alles komt in `scripts/resultaten/<variant>-<scenario>-r<herhaling>/`, met een volledig verslag in `bunk.log`.
Het enige wat je zelf doet: de uitgezette node weer starten in Educloud als het script erom vraagt.

## Parameters van `bunk.sh`

Draai `bunk.sh` altijd op de **logger**, vanuit `~/bunk-test/scripts`. Zonder parameters (`./bunk.sh`) toont hij de uitleg.

| Opdracht | Parameters | Voorbeeld |
|---|---|---|
| `test` | `<variant> <scenario> <herhaling>` | `./bunk.sh test V1 S1 1` |
| `fio` | `<variant>` | `./bunk.sh fio V3` |
| `verify` | `<run-map> <node> <apparaat>` | `./bunk.sh verify resultaten/V1-S1-r1 node2 /dev/drbd0` |
| `overzicht` | geen | `./bunk.sh overzicht` |
| `check` | `<variant>` | `./bunk.sh check V1`: staat alles klaar op de nodes? Zegt wat er mist en hoe je het oplost. |

| Parameter | Waarden | Betekenis |
|---|---|---|
| variant | `V0` lokale schijf, `V1` DRBD protocol C, `V2` DRBD protocol A, `V3` ZFS-replicatie, `V4` Ceph | welke techniek (V5: `bunk.sh test V5 S1 <herhaling>`, start `v5.sh`) |
| scenario | `S1` schrijfnode (node1) uit, `S2` replica (node2) uit | wat er uitvalt (V0 heeft alleen S1) |
| herhaling | `1`, `2`, `3` | welke keer; komt in de mapnaam, bijv. `V1-S1-r2` |

Het apparaat per variant vult `bunk.sh` zelf in: V0 `/dev/vdb`, V1/V2 `/dev/drbd0`, V3 `/dev/zvol/tank/test`, V4 `/dev/rbd0`.

**Omgevingsvariabele:** `LOGGER_IP` (standaard `10.1.1.10`), het adres waar node1 de bevestigde nummers naartoe stuurt.
Bijvoorbeeld `LOGGER_IP=10.1.1.10 ./bunk.sh test V1 S1 1`.

### Welke machine wat doet

Je geeft geen IP's op: `bunk.sh` gebruikt de namen uit `/etc/hosts` en maakt verbinding via SSH.

| Rol | Machine | IP |
|---|---|---|
| Logger: draait `bunk.sh`, `run-test.sh`, `logger.py`, het dashboard | logger | 10.1.1.10 |
| Schrijfnode: `writer.py` en fio | node1 | 10.1.1.11 |
| Replica: neemt over bij S1 (failover + verify), valt uit bij S2 | node2 | 10.1.1.12 |
| Derde node: alleen voor Ceph (derde OSD) | node3 | 10.1.1.13 |

- **S1**: node1 gaat uit, node2 neemt over. `statuslog.sh` loopt op node2.
- **S2**: node2 gaat uit, node1 blijft schrijven. `statuslog.sh` loopt op node1.

Andere nodes gebruiken? Pas in `bunk.sh`, functie `variant()`, de regel `WRITER=node1; REPLICA=node2` aan.

## Fase B: met afstand ertussen

In fase B schrijft node1 in Educloud (in Tailscale: `fontys`) naar een replica op een andere locatie.
Er zijn twee replica's, zodat we twee afstanden kunnen vergelijken: `julian` (VM bij Bunk Hosting) en
`stijn` (VM in Landhorst). Kies de replica met `NODE2`; dat is verplicht in fase B:

```bash
FASE=B NODE2=julian ./bunk.sh test V1 S1 1   # resultaten/B-julian-V1-S1-r1
FASE=B NODE2=stijn  ./bunk.sh fio V1         # resultaten/fio/fio-B-stijn-V1.json
FASE=B NODE2=julian ./bunk.sh overzicht
```

- Logger, node1 (`fontys`), `julian` en `stijn` zitten in Tailscale met de tag `tag:bunktest`; die mogen alleen elkaar bereiken.
  De bevestigingen van node1 naar de logger blijven via Educloud lopen, zodat de afstand alleen tussen node1 en de replica zit.
- De replica's hebben geen tweede schijf: de dataschijf is een schijfbestand als `/dev/loop20` (direct I/O),
  dat bij elke start wordt gekoppeld door `bunktest-schijf.service`. Dat is een beperking ten opzichte van fase A.
- Vóór elke run en fio-meting controleert `bunk.sh` of de replica bereikbaar is, waarschuwt als het toch een
  Educloud-adres (10.1.1.x) is, en slaat de rondreistijd op (`rtt.txt`, `fio/rtt-B-<replica>-<variant>.txt`).
- Bij V3 schermt de replica node1 af op zijn Tailscale-naam `fontys` (anders met `WRITER_TS=<naam>`).
- Fase A wordt nooit overschreven. Het dashboard heeft bovenaan een fasekeuze (A, B · julian, B · stijn) en onder
  *Snelheid en resources* een tabel die fase A naast elke replica in fase B zet.
- Ceph (V4) is in fase B niet getest: de VM's bij Bunk Hosting kunnen maximaal 2 GB geheugen krijgen.

## Hoe de meting werkt

1. `writer.py` schrijft op de schrijvende node genummerde blokken naar de gerepliceerde schijf.
2. Pas als de opslag een blok heeft **bevestigd**, stuurt hij het nummer naar `logger.py` op een aparte logger-VM.
3. Halverwege zet `run-test.sh` een node **hard uit** (alsof de stekker eruit gaat).
4. Na de failover kijkt `verify.py` op de overlevende node welk nummer er nog staat.
5. **Verloren = laatst bevestigd − laatst aanwezig.** `analyse.py` rekent dat om naar seconden (RPO).

De logger staat bewust buiten de nodes: anders verdwijnt het bewijs mee met de node die je uitzet.

## Varianten en scenario's

| Variant | Techniek | Apparaat | Failover na S1 (op node2) |
|---|---|---|---|
| V0 | Lokale schijf (validatie) | `/dev/vdb` | geen: node1 opnieuw starten en nalezen |
| V1 | DRBD protocol C (synchroon) | `/dev/drbd0` | `drbdadm primary --force r0` |
| V2 | DRBD protocol A (asynchroon) | `/dev/drbd0` | `drbdadm primary --force r0` |
| V3 | ZFS-replicatie (syncoid, elke minuut) | `/dev/zvol/tank/test` | geen: de kopie is direct leesbaar |
| V4 | Ceph RBD | `/dev/rbd0` | `rbd map test` |
| V5 | Back-up naar een andere node | – | `bunk.sh test V5 S1 <herhaling>` (start `v5.sh`): back-up, run, uitval, terugzetten op node2 |

- **S1:** de schrijvende node (node1) valt uit → dataverlies, failovertijd, detectietijd.
- **S2:** een replica (node2) valt uit en komt terug → bevriezing van het schrijven, detectietijd, resynctijd.

Elke test drie keer, zodat één toevalstreffer de conclusie niet bepaalt.

## De scripts (map `scripts/`)

| Bestand | Draait op | Wat het doet |
|---|---|---|
| `bunk.sh` | logger | Doet een hele test of fio-meting en haalt alle data van de nodes op (zie boven). |
| `run-test.sh` | logger | Eén uitvaltest: start logger en writer, laat 30 s schrijven, noteert het kill-tijdstip en zet de gekozen node hard uit met `sysrq b` (directe reset, zoals een stroomstoring; de node start daarna vanzelf opnieuw op). Bij S2 laat hij de writer nog 60 s doorschrijven. Daarna draait hij `analyse.py`. |
| `writer.py` | schrijvende node (sudo) | Schrijft blokken van 4 KiB met magic, run-ID, volgnummer en tijdstempel, met `O_DIRECT` en `O_SYNC`: elke schrijfactie komt pas terug als de opslag hem bevestigt. Meldt daarna het nummer via TCP aan de logger. Het run-ID zorgt dat blokken van een vorige run nooit meetellen. |
| `logger.py` | logger | Luistert op TCP-poort 9000 en schrijft elk bevestigd nummer met tijdstempel naar `acks.csv`, regel voor regel. Maakt het bestand bij de start leeg. Stopt na 60 s stilte, lang genoeg om een bevriezing bij S2 mee te meten. |
| `verify.py` | overlevende node (sudo) | Leest de schijf rechtstreeks (`O_DIRECT`, geen cache) vanaf blok 0 en telt aaneengesloten blokken van de laatste run. Print laatst aanwezig en het aantal verloren blokken. |
| `analyse.py` | logger | Haalt alles uit `acks.csv`: aantal blokken, schrijfsnelheid, langste bevriezing (ook ten opzichte van de kill), blokken per seconde (`per-seconde.csv`) en, met het nummer uit verify, het verlies in blokken en seconden (RPO). |
| `rpo.py` | logger | Alleen de RPO uitrekenen (zit ook in `analyse.py`). |
| `statuslog.sh` | overlevende node (sudo) | Logt elke seconde wat de techniek zelf meldt: `/proc/drbd`, `ceph health detail` of de laatste ZFS-snapshot. Voor deelvraag 5: hoe snel ziet de techniek dat er iets mis is? |
| `fio-jobs.fio` | schrijvende node | Drie snelheidsmetingen van 60 s: `latency-4k` (kleine schrijfacties met fsync), `iops-4k` (16 tegelijk) en `doorvoer-1m` (grote sequentiële schrijfacties). Voor deelvraag 4. |
| `resources.sh` | nodes | Logt elke seconde CPU, geheugen en schijf-I/O met `vmstat`. Voor deelvraag 4: wat kost een techniek aan resources? |

## Wat er per run wordt opgeslagen

| Bestand | Inhoud | Gemaakt door |
|---|---|---|
| `acks.csv` | `nummer,tijd` van elk bevestigd blok | `run-test.sh` (logger) |
| `kill-tijd.txt` | moment van de harde stop | `run-test.sh` |
| `logger.txt`, `writer.txt` | uitvoer van logger en writer | `run-test.sh` |
| `verify.txt` | uitvoer van `verify.py` (S1) | `bunk.sh` |
| `analyse.txt`, `per-seconde.csv` | analyse van de run | `analyse.py` |
| `status.log` | statuslog van de overlevende node | `bunk.sh` |
| `failover-s.txt` | duur van het failover-commando (S1) | `bunk.sh` |
| `resync-s.txt` | duur van de resync na terugkomst (S2) | `bunk.sh` |
| `bunk.log` | volledig verslag van de run | `bunk.sh` |

`bunk.sh fio <V>` zet `fio-<V>.json` in `resultaten/fio/` en `res-<V>-<node>.log` in `resultaten/resources/`.

## Dashboard

In `dashboard/` staat een webpagina die alle resultaten laat zien: samenvatting, voortgang van de testmatrix,
grafieken per deelvraag, één run in detail en een viewer voor alle logs en fio-bestanden.
Zie `dashboard/README.md` voor lokaal testen en uitrollen op de logger met Cloudflare Tunnel.

## Voorbereiding (eenmalig)

- Repo op alle VM's als `~/bunk-test` (`git clone ... ~/bunk-test`), bijwerken met `git pull`.
- Op node1–3 sudo zonder wachtwoord:
  `echo "$USER ALL=(ALL) NOPASSWD:ALL" | sudo tee /etc/sudoers.d/bunktest`
- Op de logger een SSH-sleutel naar de nodes: `ssh-keygen` en `ssh-copy-id node1` (ook node2 en node3).
- Poort 9000 op de logger bereikbaar voor de nodes.
- `/etc/hosts` op alle VM's: logger 10.1.1.10, node1 .11, node2 .12, node3 .13.

## Stap 0: de meetmethode valideren

Draai eerst tests waarvan je de uitkomst kent, voordat je conclusies trekt:

| Test | Verwacht | Wijkt het af? |
|---|---|---|
| `bunk.sh test V0 S1 1` | 0 verloren | De schijfcache van de VM bevestigt te vroeg: benoem dit als beperking. |
| `bunk.sh test V1 S1 1` | 0 verloren | Er klopt iets in de opstelling, niet in DRBD. |
| `bunk.sh test V2 S1 1` | 0 of klein verlies | Verwacht gedrag van asynchrone replicatie. |

## Met de hand (zonder `bunk.sh`)

```bash
# op de logger
~/bunk-test/scripts/run-test.sh V1 S1 1 node1 node1 /dev/drbd0 10.1.1.10
# op node2: failover en verify (sla de uitvoer op voor het dashboard)
ssh node2 "sudo drbdadm primary --force r0"
ssh node2 "sudo python3 ~/bunk-test/scripts/verify.py /dev/drbd0 <laatst bevestigd>" | tee ~/bunk-test/scripts/resultaten/V1-S1-r1/verify.txt
# analyse met verlies en RPO
python3 ~/bunk-test/scripts/analyse.py ~/bunk-test/scripts/resultaten/V1-S1-r1/acks.csv <laatst aanwezig> ~/bunk-test/scripts/resultaten/V1-S1-r1/kill-tijd.txt
```
