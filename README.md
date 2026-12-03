# Bunk Hosting – meetscripts testopstelling
 
Scripts voor het persoonlijke onderzoek naar gedeelde, gerepliceerde opslag voor Bunk Hosting.
Ze meten bij DRBD, ZFS-replicatie en Ceph hoeveel data verloren gaat als een node hard uitvalt,
hoe snel het herstel is en hoe snel er geschreven wordt.
 
> **Let op:** `writer.py` en `fio-jobs.fio` overschrijven het apparaat dat je opgeeft.
> Gebruik alleen de lege test-dataschijf, nooit een schijf met echte (klant)data.
 
## Hoe de meting werkt
 
1. `writer.py` schrijft op de schrijvende node genummerde blokken naar de gerepliceerde schijf.
2. Pas als de opslag een blok heeft **bevestigd**, stuurt hij het nummer naar `logger.py` op een aparte logger-VM.
3. Halverwege zet `run-test.sh` een node **hard uit** (alsof de stekker eruit gaat).
4. Na de failover kijkt `verify.py` op de overlevende node welk nummer er nog staat.
5. **Verloren = laatst bevestigd − laatst aanwezig.** `rpo.py` rekent dat om naar seconden.
De logger staat bewust buiten de nodes: anders verdwijnt het bewijs mee met de node die je uitzet.
 
## De scripts
 
| Bestand | Draait op | Wat het doet |
|---|---|---|
| `writer.py` | schrijvende node (sudo) | Schrijft blokken van 4 KiB met magic, run-ID, volgnummer en tijdstempel. Schrijft met `O_DIRECT` en `O_SYNC`, dus elke schrijfactie komt pas terug als de opslag hem bevestigt. Meldt daarna het nummer via TCP aan de logger. Het run-ID zorgt dat blokken van een vorige run nooit meetellen. |
| `logger.py` | logger-VM | Luistert op TCP-poort 9000, schrijft elk bevestigd nummer met tijdstempel naar `acks.csv` (regel voor regel, dus er blijft niets in een buffer hangen). Stopt na 5 seconden stilte, dus vanzelf na een harde stop. |
| `verify.py` | overlevende node (sudo) | Leest de schijf rechtstreeks (`O_DIRECT`, geen cache) vanaf blok 0. Telt aaneengesloten blokken met het run-ID van de laatste run en print laatst aanwezig en het aantal verloren blokken. |
| `rpo.py` | logger-VM | Zoekt in `acks.csv` de tijd van het laatst bevestigde en het laatst aanwezige nummer en geeft het verschil: het dataverlies in seconden (RPO). |
| `run-test.sh` | logger-VM | Draait één uitvaltest: start logger en writer, laat 30 s schrijven, noteert het kill-tijdstip en zet de gekozen node direct uit via `sysrq` (geen nette shutdown). Bij S2 laat hij de writer nog 60 s doorschrijven. Bewaart alles in `resultaten/<variant>-<scenario>-r<herhaling>/`. |
| `statuslog.sh` | overlevende node(s) (sudo) | Logt elke seconde wat de techniek zelf meldt: `/proc/drbd`, `ceph health detail` of de laatste ZFS-snapshot. Voor deelvraag 5: hoe snel ziet de techniek dat er iets mis is? |
| `fio-jobs.fio` | schrijvende node | Drie snelheidsmetingen van 60 s: `latency-4k` (kleine schrijfacties met fsync, gemiddelde en p99), `iops-4k` (16 tegelijk) en `doorvoer-1m` (grote sequentiële schrijfacties in MB/s). Voor deelvraag 4. |
 
## Voorbereiding (eenmalig)
 
- Scripts op alle VM's in `~/bunk-test` (bijvoorbeeld met `git clone`).
- Op node1–3 sudo zonder wachtwoord:
  `echo "$USER ALL=(ALL) NOPASSWD:ALL" | sudo tee /etc/sudoers.d/bunktest`
- Op de logger een SSH-sleutel naar de nodes: `ssh-keygen` en `ssh-copy-id julian@node1` (ook node2 en node3).
- Poort 9000 op de logger bereikbaar voor de nodes.
## Stap 0: de meetmethode valideren
 
Draai eerst tests waarvan je de uitkomst kent, voordat je conclusies trekt:
 
| Test | Verwacht | Wijkt het af? |
|---|---|---|
| V0: lokale schijf, node uit, zelfde schijf nalezen | 0 verloren | De schijfcache van de VM bevestigt te vroeg: benoem dit als beperking. |
| V1: DRBD protocol C | 0 verloren | Er klopt iets in de opstelling, niet in DRBD. |
| V2: DRBD protocol A | 0 of klein verlies | Verwacht gedrag van asynchrone replicatie. |
 
## Voorbeelden
 
Uitvaltest S1 met DRBD protocol C, herhaling 1 (op de logger):
 
```bash
~/bunk-test/run-test.sh V1 S1 1 julian@node1 julian@node1 /dev/drbd0 <ip-van-logger>
```
 
Daarna op node2:
 
```bash
sudo drbdadm primary --force r0
sudo python3 ~/bunk-test/verify.py /dev/drbd0 <laatst bevestigd nummer>
```
 
Dataverlies in seconden (op de logger):
 
```bash
python3 ~/bunk-test/rpo.py ~/bunk-test/resultaten/V1-S1-r1/acks.csv <laatst aanwezig nummer>
```
 
Snelheidsmeting (op node1):
 
```bash
sudo DEV=/dev/drbd0 fio ~/bunk-test/fio-jobs.fio
```
 
Statuslog tijdens een test (op node2):
 
```bash
sudo ~/bunk-test/statuslog.sh drbd > status-V1-S1-r1.log
```
 
## Scenario's
 
- **S1:** de schrijvende node valt uit → meet dataverlies en tijd tot beschikbaar.
- **S2:** een replica valt uit en komt terug → meet of schrijven doorgaat en hoe lang de resync duurt.
Elke test drie keer, zodat één toevalstreffer de conclusie niet bepaalt.
 