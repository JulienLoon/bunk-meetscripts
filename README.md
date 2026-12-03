# Bunk Hosting – meetscripts testopstelling

| Bestand | Draait op | Doel |
|---|---|---|
| writer.py | schrijvende node | genummerde blokken schrijven, bevestigde nummers melden |
| logger.py | machine buiten de nodes | bevestigde nummers bewaren in acks.csv |
| verify.py | overlevende node | laatst aanwezige nummer zoeken, verlies uitrekenen |
| statuslog.sh | elke node | elke seconde de status van DRBD/Ceph/ZFS loggen |
| rpo.py | logger-machine | verlies in tijd (RPO): `rpo.py acks.csv <laatst aanwezig>` |
| run-test.sh | logger-machine | één uitvaltest draaien (30 s schrijven, dan harde stop) |
| fio-jobs.fio | schrijvende node | snelheidsmetingen: `DEV=/dev/drbd0 fio fio-jobs.fio` |

Let op: writer.py OVERSCHRIJFT het opgegeven apparaat. Gebruik alleen de lege testschijf,
nooit een schijf met echte (klant)data.

Voorbereiding (eenmalig):
- Op node1-3: `echo "$USER ALL=(ALL) NOPASSWD:ALL" | sudo tee /etc/sudoers.d/bunktest`
- Op de logger: `ssh-keygen` en `ssh-copy-id julian@node1` (en node2, node3)

Voorbeeld S1 met DRBD protocol C, herhaling 1 (op de logger):
    ~/bunk-test/run-test.sh V1 S1 1 julian@node1 julian@node1 /dev/drbd0 <ip-van-logger>
    # daarna op node 2:
    sudo drbdadm primary --force r0
    sudo python3 ~/bunk-test/verify.py /dev/drbd0 <laatst bevestigd nummer>
