#!/usr/bin/env bash
# Logt elke seconde CPU, geheugen en schijf-I/O (vmstat) met tijdstempel.
# Deelvraag 4: wat kost een techniek aan resources? Draai op de schrijvende
# node (en een replica) tijdens fio of een uitvaltest; stop met Ctrl+C.
# Gebruik: resources.sh <uitvoerbestand>
# Kolommen: us/sy = CPU gebruiker/systeem (%), wa = wachten op schijf (%),
# free/buff/cache = geheugen (KiB), bi/bo = blokken gelezen/geschreven per s.
exec vmstat -n -w -t 1 > "${1:?gebruik: resources.sh <uitvoerbestand>}"
