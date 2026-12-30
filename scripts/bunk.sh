#!/usr/bin/env bash
# bunk.sh – één script voor de hele test, draait op de logger-VM.
#
#   bunk.sh test <variant> <scenario> <herhaling>   volledige uitvaltest
#   bunk.sh fio <variant>                           snelheid (fio) + CPU/geheugen
#   bunk.sh verify <run-map> <node> <apparaat>      alleen verify opnieuw doen
#   bunk.sh overzicht                               welke runs zijn al gedaan
#   bunk.sh check <variant>                         staat alles klaar voor deze variant?
#
# Fase B (met afstand tussen node1 en de replica, via Tailscale):
#   FASE=B NODE2=julian bunk.sh test V1 S1 1   runs in resultaten/B-julian-V1-S1-r1, fio in fio-B-julian-V1.json
#   FASE=B NODE2=stijn  bunk.sh fio V1         idem met de replica in Landhorst
#   NODE2 is verplicht in fase B: zo blijven de metingen per locatie apart. Zonder FASE is het fase A.
#
# Voorbeelden:
#   bunk.sh test V1 S1 1     DRBD protocol C, schrijfnode valt uit, herhaling 1
#   bunk.sh test V4 S2 3     Ceph, replica valt uit, herhaling 3
#   bunk.sh test V5 S1 1     back-up: start v5.sh (back-up, uitval, terugzetten op node2)
#   bunk.sh fio V3           fio op ZFS, met resource-log op node1 en node2
#
# Wat "test" doet, in deze volgorde:
#   1. statuslog.sh starten op de node die blijft staan (deelvraag 5)
#   2. run-test.sh: schrijven, node hard uit, acks opslaan
#   3. S1: failover op de overlevende node (vraagt eerst om bevestiging)
#      en verify.py, uitvoer naar verify.txt
#   4. jou vragen de uitgezette node weer te starten in Educloud, wachten
#      tot hij terug is en (bij S2) meten hoe lang de resync duurt
#   5. statuslog ophalen, analyse.py draaien, alles in resultaten/<run>/
# Alles wat het doet staat ook in resultaten/<run>/bunk.log.
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
RES="$DIR/resultaten"
LOGGER_IP="${LOGGER_IP:-10.1.1.10}"
FASE="${FASE:-A}"
case "$FASE" in
  A) PRE=""; NODE2="${NODE2:-node2}"; WRITER_NAAM=node1; REPLICA_SCHIJF=/dev/vdb ;;
  B) [[ "${NODE2:-}" =~ ^[a-z0-9]+$ ]] || { echo "In fase B kies je de replica met NODE2, bijv. FASE=B NODE2=julian ./bunk.sh ... (alleen kleine letters en cijfers)"; exit 1; }
     PRE="B-$NODE2-"
     WRITER_NAAM="${WRITER_TS:-fontys}"                   # zo heet node1 in Tailscale; nodig voor de afscherming bij V3
     REPLICA_SCHIJF="${REPLICA_SCHIJF:-/dev/loop20}" ;;   # de replica's in fase B hebben een schijfbestand als loop-device
  *) echo "FASE moet A of B zijn (nu: $FASE)"; exit 1 ;;
esac
REMOTE_SCRIPTS="~/bunk-test/scripts"
SSH="ssh -n -o ConnectTimeout=5 -o ServerAliveInterval=2 -o ServerAliveCountMax=3 -o BatchMode=yes"

rood() { printf '\033[31m%s\033[0m\n' "$*"; }
groen() { printf '\033[32m%s\033[0m\n' "$*"; }
stap() { printf '\n\033[1;34m== %s\033[0m\n' "$*"; }
fout() { rood "FOUT: $*"; exit 1; }
# Voor het dashboard: zolang een test of fio loopt, staat in resultaten/bezig.txt wat er bezig is
# (regel 1: omschrijving, regel 2: starttijd, regel 3: map van de run). Het bestand verdwijnt aan het eind vanzelf.
bezig_start() { printf '%s\n%s\n%s\n' "$1" "$(date +%s)" "${2:-}" > "$RES/bezig.txt"; trap 'rm -f "$RES/bezig.txt"' EXIT; }
vraag() { local a; read -r -p "$1 [j/N] " a; [[ "$a" =~ ^[jJyY]$ ]]; }

# ---------- instellingen per variant (uit het testdocument) ----------
variant() {
  WRITER=node1; REPLICA=$NODE2; FAILOVER=""; RESYNC=""; RESYNC_OP=overlevende; HERSTEL=""; FENCE=""; UNFENCE=""
  case "$1" in
    V0) NAAM="Lokale schijf"; DEV=/dev/vdb; VDEV=/dev/vdb; REPLICA=node1; STATUS=""
        HERSTEL="Niets: lokale schijf." ;;
    V1|V2)
        [ "$1" = V1 ] && NAAM="DRBD protocol C" || NAAM="DRBD protocol A"
        DEV=/dev/drbd0; VDEV=/dev/drbd0; STATUS=drbd
        FAILOVER="sudo drbdadm primary --force r0"
        RESYNC="grep -q 'ds:UpToDate/UpToDate' /proc/drbd"
        HERSTEL="Op node1: drbdadm up r0; drbdadm disconnect r0; drbdadm secondary r0; drbdadm connect --discard-my-data r0. Op $NODE2: drbdadm connect r0. Na de resync: $NODE2 secondary, node1 primary." ;;
    V3) NAAM="ZFS-replicatie"; DEV=/dev/zvol/tank/test; VDEV=/dev/zvol/tank/test; STATUS=zfs
        RESYNC_OP=terug   # nieuwe snapshot moet op de teruggekomen node staan
        RESYNC="[ \"\$(sudo zfs list -Hp -t snapshot -d 1 -o creation -s creation tank/test | tail -1)\" -ge __TERUG__ ]"
        # S1: na de kill wordt node1 op node2 afgeschermd (SSH van node1 dicht), zodat node1 na zijn
        # herstart via cron geen nieuwere snapshot meer kan sturen voordat verify heeft gekeken.
        FENCE="sudo iptables -I INPUT -s \$(getent hosts $WRITER_NAAM | awk '{print \$1}') -p tcp --dport 22 -j REJECT"
        UNFENCE="while sudo iptables -D INPUT -s \$(getent hosts $WRITER_NAAM | awk '{print \$1}') -p tcp --dport 22 -j REJECT 2>/dev/null; do :; done"
        HERSTEL="Niets nodig: de afscherming van node1 is na de verify opgeheven en syncoid gaat elke minuut vanzelf verder. Check: nieuwe snapshot op $NODE2 (zfs list -t snapshot)." ;;
    V4) NAAM="Ceph"; DEV=/dev/rbd0; VDEV=/dev/rbd0; STATUS=ceph
        FAILOVER="sudo rbd map test"
        RESYNC="sudo ceph health | grep -q HEALTH_OK"
        HERSTEL="Op $NODE2: rbd unmap /dev/rbd0. Op node1: rbd map test. Wacht tot ceph -s weer HEALTH_OK is." ;;
    *) fout "onbekende variant '$1' (V0 t/m V4; V5 alleen met 'bunk.sh test V5 S1 <herhaling>')" ;;
  esac
  [ "$FASE" = B ] && [ "$1" = V0 ] && fout "V0 heeft geen replica: in fase B heeft V0 geen zin"
  [ "$FASE" = B ] && [ "$1" = V4 ] && fout "Ceph (V4) doen we niet in fase B: de VM's hebben maximaal 2 GB geheugen"
  return 0
}

# ---------- benodigdheden per variant ----------
# Elke regel: node | controle (shell) | wat je mist / hoe je het oplost
schijf() { [ "$1" = node1 ] && echo /dev/vdb || echo "$REPLICA_SCHIJF"; }   # dataschijf per node
benodigd() {
  local V=$1 fio=${2:-}
  echo "node1^test -b /dev/vdb^lege dataschijf /dev/vdb (10 GB) koppelen in Educloud"
  echo "node1^sudo -n true^sudo zonder wachtwoord: echo \"\$USER ALL=(ALL) NOPASSWD:ALL\" | sudo tee /etc/sudoers.d/bunktest"
  echo "node1^test -f ~/bunk-test/scripts/writer.py^scripts: git clone/pull naar ~/bunk-test"
  [ -n "$fio" ] && echo "node1^command -v fio^fio: sudo apt install -y fio"
  case "$V" in
    V1|V2)
      for n in node1 $NODE2; do
        echo "$n^test -b $(schijf $n)^lege dataschijf $(schijf $n) op $n"
        echo "$n^sudo -n true^sudo zonder wachtwoord op $n"
        echo "$n^test -f ~/bunk-test/scripts/verify.py^scripts op $n (git pull)"
        echo "$n^command -v drbdadm^DRBD-tools: sudo apt install -y drbd-utils"
        echo "$n^test -f /etc/drbd.d/r0.res^configbestand /etc/drbd.d/r0.res (zie testdocument, V1/V2 stap 2)"
        echo "$n^grep -q 'cs:' /proc/drbd^DRBD-resource niet actief op $n: sudo drbdadm up r0 (na een eerdere test: zie 'terug naar de begintoestand'; alleen bij een nieuwe installatie eerst create-md)"
      done
      echo "node1^grep -q 'ro:Primary' /proc/drbd^node1 is niet primary: sudo drbdadm primary --force r0 (alleen op node1)"
      [ "$V" = V2 ] && echo "node1^grep -q 'protocol A' /etc/drbd.d/r0.res^V2 vraagt protocol A: zet 'protocol A;' in r0.res op beide nodes en draai sudo drbdadm adjust r0"
      [ "$V" = V1 ] && echo "node1^grep -q 'protocol C' /etc/drbd.d/r0.res^V1 vraagt protocol C: zet 'protocol C;' in r0.res op beide nodes en draai sudo drbdadm adjust r0" ;;
    V3)
      for n in node1 $NODE2; do
        echo "$n^test -f ~/bunk-test/scripts/verify.py^scripts op $n (git pull)"
        echo "$n^sudo -n true^sudo zonder wachtwoord op $n"
        echo "$n^command -v zfs^ZFS-tools: sudo apt install -y zfsutils-linux sanoid"
        echo "$n^sudo zpool list tank^pool ontbreekt: sudo zpool create tank $(schijf $n)"
      done
      echo "node1^command -v syncoid^syncoid: sudo apt install -y sanoid"
      echo "node1^test -b /dev/zvol/tank/test^zvol ontbreekt: sudo zfs create -V 8G tank/test"
      echo "node1^sudo ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new root@$NODE2 true^root op node1 kan niet zonder wachtwoord naar node2: sudo ssh-copy-id root@$NODE2"
      echo "$NODE2^sudo zfs list tank/test^eerste kopie ontbreekt: op node1 sudo syncoid tank/test root@$NODE2:tank/test"
      echo "node1^test -f /etc/cron.d/bunk-syncoid^cron voor syncoid elke minuut: /etc/cron.d/bunk-syncoid (zie testdocument)"
      echo "$NODE2^command -v iptables^iptables ontbreekt op node2: sudo apt install -y iptables"
      echo "$NODE2^! sudo iptables -S INPUT | grep -q -- '--dport 22 -j REJECT'^node1 is nog afgeschermd op $NODE2 (van een afgebroken test): ssh $NODE2 \"sudo iptables -D INPUT -s 10.1.1.11 -p tcp --dport 22 -j REJECT\"" ;;
    V4)
      for n in node1 $NODE2 node3; do
        echo "$n^command -v podman^Ceph-basis: sudo apt install -y podman lvm2 chrony"
        echo "$n^sudo -n true^sudo zonder wachtwoord op $n"
      done
      for n in node1 $NODE2; do
        echo "$n^test -f ~/bunk-test/scripts/verify.py^scripts op $n (git pull)"
        echo "$n^command -v ceph^ceph-common: sudo apt install -y ceph-common ($NODE2 is ook beheernode)"
        echo "$n^sudo ceph -s^Ceph niet bereikbaar vanaf $n (op $NODE2: label _admin, zie testdocument)"
      done
      echo "node1^command -v cephadm^cephadm: sudo apt install -y cephadm, daarna cephadm bootstrap --mon-ip 10.1.1.11"
      echo "node1^[ \"\$(sudo ceph osd stat -f json | python3 -c 'import json,sys; print(json.load(sys.stdin)[\"num_up_osds\"])')\" -ge 3 ]^niet alle 3 OSD's draaien: sudo ceph orch daemon add osd nodeX:/dev/vdb"
      echo "node1^sudo rbd info test^RBD-image 'test' ontbreekt (zie testdocument, V4 pool en image)"
      echo "node1^test -b /dev/rbd0^image niet gemapt op node1: sudo rbd map test" ;;
  esac
}

fase_b_check() {   # fase B: is de replica echt de verre node, en wat is de rondreistijd? schrijft ping-uitvoer naar $1
  local uit=$1 ip
  ip=$($SSH "$WRITER" "getent hosts $NODE2 | awk '{print \$1}'" 2>/dev/null)
  [ -n "$ip" ] || fout "$NODE2 is op $WRITER niet bekend: staat Tailscale (MagicDNS) aan, of zet het Tailscale-adres van $NODE2 in /etc/hosts op $WRITER en op de logger"
  case "$ip" in 10.1.1.*) rood "LET OP: $NODE2 wijst op $WRITER naar $ip, een Educloud-adres. Dan is er geen afstand en is dit geen fase B."; vraag "Toch doorgaan?" || exit 1 ;; esac
  $SSH "$WRITER" "ping -c 10 -q $NODE2" > "$uit" 2>&1 || fout "$WRITER kan $NODE2 ($ip) niet pingen: staat Tailscale aan op beide?"
  groen "fase B: $WRITER -> $NODE2 ($ip), rondreistijd $(grep -oP 'rtt[^=]*= \K[0-9.]+/[0-9.]+' "$uit" | awk -F/ '{print "min "$1" ms, gem "$2" ms"}')"
}

cmd_check() {   # cmd_check <variant> [fio]  → 0 als alles klaarstaat
  local V=$1; variant "$V"
  stap "Benodigdheden voor $V ($NAAM)"
  local mis=0 node controle uitleg
  while IFS='^' read -r node controle uitleg; do
    if $SSH "$node" "$controle" >/dev/null 2>&1; then groen "  ok   $node: $controle"
    else rood "  MIST $node: $uitleg"; mis=$((mis + 1)); fi
  done < <(benodigd "$V" "${2:-}" | awk -F'^' '!gezien[$1 FS $2]++')
  if [ $mis -eq 0 ]; then groen "Alles staat klaar voor $V."; else rood "$mis ding(en) ontbreken nog voor $V. Los ze op en draai: ./bunk.sh check $V"; fi
  return $mis
}

wacht_op_node() {   # wacht tot een node weer via SSH bereikbaar is
  local node=$1 start=$SECONDS
  printf "Wachten tot %s terug is " "$node"
  until $SSH "$node" true 2>/dev/null; do
    printf "."; sleep 3
    [ $((SECONDS - start)) -gt 900 ] && { echo; rood "$node na 15 minuten nog niet terug"; return 1; }
  done
  echo; groen "$node is terug na $((SECONDS - start)) s"
}

laatst_bevestigd() { tail -1 "$1/acks.csv" 2>/dev/null | cut -d, -f1; }

doe_verify() {      # doe_verify <run-map> <node> <apparaat>
  local map=$1 node=$2 dev=$3 nr
  nr=$(laatst_bevestigd "$map")
  [ -n "$nr" ] || { rood "geen acks.csv in $map: verify overgeslagen"; return 1; }
  echo "verify op $node, $dev, laatst bevestigd $nr"
  local rid; rid=$(grep -oP 'run-id \K\d+' "$map/writer.txt" 2>/dev/null | head -1)
  [ -n "$rid" ] || rood "geen run-id in writer.txt: verify kan niet controleren of de data van deze run is"
  $SSH "$node" "sudo python3 $REMOTE_SCRIPTS/verify.py $dev $nr $rid" | tee "$map/verify.txt"
  local aanw
  aanw=$(grep -oP 'laatst aanwezig:\s*\K-?\d+' "$map/verify.txt") || { rood "verify gaf geen 'laatst aanwezig'"; return 1; }
  python3 "$DIR/analyse.py" "$map/acks.csv" "$aanw" "$map/kill-tijd.txt" | tee "$map/analyse.txt"
}

# ---------- bunk.sh test ----------
cmd_test() {
  [ $# -eq 3 ] || fout "gebruik: bunk.sh test <V0-V5> <S1|S2> <herhaling>"
  local V=$1 S=$2 R=$3
  if [ "$V" = V5 ]; then   # back-up: eigen verloop (geen replicatie, failover of resync), zie v5.sh
    [ "$S" = S1 ] || fout "V5 (back-up) heeft alleen S1"
    [ "$FASE" = A ] || fout "V5 (back-up) doen we alleen in fase A"
    exec "$DIR/v5.sh" "$R"
  fi
  variant "$V"
  [[ "$S" =~ ^S[12]$ ]] || fout "scenario moet S1 of S2 zijn"
  [ "$V" = V0 ] && [ "$S" = S2 ] && fout "V0 heeft geen replica: S2 bestaat niet"
  local KILL SURV
  if [ "$S" = S1 ]; then KILL=$WRITER; SURV=$REPLICA; else KILL=$REPLICA; SURV=$WRITER; fi
  local MAP="$RES/${PRE}${V}-${S}-r${R}"
  if [ -e "$MAP/acks.csv" ]; then vraag "$MAP bestaat al. Overschrijven?" || exit 0; rm -rf "$MAP"; fi
  mkdir -p "$MAP"
  bezig_start "Test $V $S herhaling $R${PRE:+ (fase B · $NODE2)}" "$(basename "$MAP")"
  exec > >(tee -a "$MAP/bunk.log") 2>&1

  stap "$V ($NAAM), $S, herhaling $R, fase $FASE${PRE:+ (replica $NODE2)}"
  echo "schrijfnode $WRITER, uit te zetten $KILL, overlevende $SURV, apparaat $DEV"
  echo "Gestart: $(date '+%F %T')"

  stap "1/5 Controle vooraf"
  for n in $(echo "$WRITER $KILL $SURV" | tr ' ' '\n' | sort -u); do
    $SSH "$n" true 2>/dev/null && groen "$n bereikbaar" || fout "$n niet bereikbaar via SSH"
  done
  if [ "$V" = V4 ]; then   # node3 doet niet mee in de test, maar bewaart de derde kopie
    $SSH node3 true 2>/dev/null && groen "node3 bereikbaar (derde kopie)" \
      || { rood "LET OP: node3 niet bereikbaar: Ceph heeft dan maar 2 kopieen, de test is niet eerlijk"; vraag "Toch doorgaan?" || exit 1; }
  fi
  [ "$FASE" = B ] && fase_b_check "$MAP/rtt.txt"
  cmd_check "$V" || { vraag "Er ontbreekt iets (zie boven). Toch doorgaan?" || exit 1; }
  $SSH "$WRITER" "test -b $DEV" || fout "$DEV bestaat niet op $WRITER (is $NAAM opgezet?)"
  if [ -n "$RESYNC" ] && [ "$V" != V3 ]; then
    $SSH "$SURV" "$RESYNC" 2>/dev/null && groen "$NAAM is in orde (gesynchroniseerd)" \
      || { rood "$NAAM lijkt niet gesynchroniseerd op $SURV"; vraag "Toch doorgaan?" || exit 1; }
  fi

  local STATUS_AAN=0
  if [ -n "$STATUS" ] && [ "$SURV" != "$KILL" ]; then
    stap "2/5 statuslog.sh starten op $SURV"
    $SSH "$SURV" "sudo pkill -f '[s]tatuslog.sh'" || true   # oude statuslog opruimen (eigen opdracht, anders raakt pkill zichzelf)
    $SSH "$SURV" "nohup sudo timeout 1800 bash $REMOTE_SCRIPTS/statuslog.sh $STATUS > /tmp/status.log 2>&1 < /dev/null &" \
      && { STATUS_AAN=1; groen "statuslog loopt"; } || rood "statuslog kon niet starten (test gaat door)"
  else
    stap "2/5 statuslog overgeslagen (geen overlevende node om te meten)"
  fi

  stap "3/5 Uitvaltest (run-test.sh)"
  if [ "$S" = S1 ] && [ -n "$FENCE" ]; then
    echo "Na de kill wordt $KILL op $SURV afgeschermd (fencing), zodat hij na zijn herstart niets meer kan sturen."
    RUN_PRE="$PRE" NA_KILL_NODE="$SURV" NA_KILL_CMD="$FENCE" "$DIR/run-test.sh" "$V" "$S" "$R" "$WRITER" "$KILL" "$DEV" "$LOGGER_IP" || rood "run-test.sh gaf een fout"
  else
    RUN_PRE="$PRE" "$DIR/run-test.sh" "$V" "$S" "$R" "$WRITER" "$KILL" "$DEV" "$LOGGER_IP" || rood "run-test.sh gaf een fout"
  fi
  local NR; NR=$(laatst_bevestigd "$MAP")
  [ -n "$NR" ] || fout "geen bevestigde blokken in acks.csv: kijk in $MAP/writer.txt en logger.txt"
  groen "laatst bevestigd: $NR"

  stap "4/5 Herstel en verify"
  if [ "$S" = S1 ]; then
    if [ "$SURV" = "$KILL" ]; then
      echo ">>> $KILL is gereset en start vanzelf opnieuw op. Komt hij niet terug: Start instance in Educloud."
      wacht_op_node "$KILL" || fout "node niet terug"
    elif [ -n "$FAILOVER" ]; then
      echo "Failover op $SURV: $FAILOVER"
      if vraag "Uitvoeren?"; then
        local T0=$SECONDS
        if $SSH "$SURV" "$FAILOVER"; then groen "failover gelukt in $((SECONDS - T0)) s"; echo "$((SECONDS - T0))" > "$MAP/failover-s.txt"
        else rood "failover mislukt"; [ "$V" = V4 ] && echo "Tip: op $SURV 'sudo ceph osd blocklist add 10.1.1.11' en opnieuw 'sudo rbd map test'."
             vraag "Heb je het zelf opgelost en wil je verify toch draaien?" || fout "gestopt na mislukte failover"; fi
      fi
    fi
    doe_verify "$MAP" "$SURV" "$VDEV" || rood "verify niet gelukt: later opnieuw met  bunk.sh verify $MAP $SURV $VDEV"
    if [ -n "$UNFENCE" ]; then
      [ -f "$MAP/fence-tijd.txt" ] && groen "$KILL was afgeschermd vanaf $(awk -v k="$(cat "$MAP/kill-tijd.txt")" '{printf "%.1f", $1-k}' "$MAP/fence-tijd.txt") s na de kill" || rood "LET OP: geen fence-tijd.txt: was $KILL wel afgeschermd? Deze run is dan niet betrouwbaar."
      $SSH "$SURV" "$UNFENCE" && groen "afscherming van $KILL op $SURV opgeheven" || rood "afscherming opheffen mislukt: ssh $SURV \"sudo iptables -D INPUT -s 10.1.1.11 -p tcp --dport 22 -j REJECT\""
    fi
    if [ "$SURV" != "$KILL" ]; then
      echo ">>> $KILL start vanzelf opnieuw op (reset). Komt hij niet terug: Start instance in Educloud."
      wacht_op_node "$KILL" || true
    fi
  else
    echo ">>> $KILL start vanzelf opnieuw op (reset). Komt hij niet terug: Start instance in Educloud. De resync-meting begint zodra hij terug is."
    wacht_op_node "$KILL" || fout "node niet terug"
    local TERUG; TERUG=$(date +%s)
    if [ -n "$RESYNC" ]; then
      local CHECK=${RESYNC//__TERUG__/$TERUG}
      if [ "$V" = V1 ] || [ "$V" = V2 ]; then
        echo "DRBD op $KILL weer aanzetten (drbdadm up r0)"
        # in fase B is de schijf van de replica een loop-device dat bij het opstarten wordt gekoppeld: daar eerst op wachten
        $SSH "$KILL" "for i in \$(seq 30); do test -b $(schijf "$KILL") && exit 0; sleep 2; done; exit 1" \
          || rood "$(schijf "$KILL") op $KILL is er na 60 s nog niet (bunktest-schijf.service?)"
        $SSH "$KILL" "grep -q 'cs:' /proc/drbd 2>/dev/null || sudo drbdadm up r0" && groen "r0 is up op $KILL" || rood "drbdadm up r0 op $KILL mislukt: doe het met de hand"
      fi
      printf "Wachten op resync "
      local T0=$SECONDS
      local OP=$SURV; [ "$RESYNC_OP" = terug ] && OP=$KILL
      until $SSH "$OP" "$CHECK" 2>/dev/null; do
        printf "."; sleep 2
        [ $((SECONDS - T0)) -gt 1800 ] && { echo; rood "resync na 30 min niet klaar"; break; }
      done
      echo; local DUUR=$((SECONDS - T0))
      echo "$DUUR" > "$MAP/resync-s.txt"; groen "resync klaar na $DUUR s (opgeslagen in resync-s.txt)"
    fi
  fi

  stap "5/5 Ophalen en analyseren"
  if [ $STATUS_AAN = 1 ]; then
    $SSH "$SURV" "sudo pkill -f '[s]tatuslog.sh'" || true
    scp -q -o BatchMode=yes "$SURV:/tmp/status.log" "$MAP/status.log" && groen "status.log opgehaald" || rood "status.log niet opgehaald"
  fi
  [ -f "$MAP/analyse.txt" ] || python3 "$DIR/analyse.py" "$MAP/acks.csv" - "$MAP/kill-tijd.txt" > "$MAP/analyse.txt"
  echo
  echo "Terug naar de begintoestand voor de volgende run:"
  if [ "$S" = S2 ] && { [ "$V" = V1 ] || [ "$V" = V2 ]; }; then
    echo "  Niets nodig: DRBD is al hersteld (node1 primary, UpToDate/UpToDate)."
  else
    echo "  $HERSTEL"
  fi
  groen "Klaar: $MAP"
}

# ---------- bunk.sh fio ----------
cmd_fio() {
  [ $# -eq 1 ] || fout "gebruik: bunk.sh fio <V0-V4>"
  local V=$1; variant "$V"
  mkdir -p "$RES/fio" "$RES/resources"
  local NODES="$WRITER"; [ "$REPLICA" != "$WRITER" ] && NODES="$WRITER $REPLICA"
  [ "$V" = V4 ] && NODES="$NODES node3"   # Ceph: node3 bewaart de derde kopie en doet dus ook werk
  if [ -e "$RES/fio/fio-${PRE}$V.json" ]; then
    vraag "fio-${PRE}$V.json bestaat al. Overschrijven? (de oude meting gaat naar scripts/oude-metingen/)" || exit 0
    local OUD="$DIR/oude-metingen/fio-${PRE}$V-$(date +%Y%m%d-%H%M%S)"; mkdir -p "$OUD"
    mv "$RES/fio/fio-${PRE}$V.json" "$OUD/"; mv "$RES/fio/rtt-${PRE}$V.txt" "$OUD/" 2>/dev/null; mv "$RES"/resources/res-${PRE}$V-*.log "$OUD/" 2>/dev/null || true
    groen "oude meting bewaard in $OUD"
  fi
  bezig_start "fio-meting $V${PRE:+ (fase B · $NODE2)}, duurt ruim 3 minuten"
  [ "$FASE" = B ] && fase_b_check "$RES/fio/rtt-${PRE}$V.txt"
  stap "fio voor $V ($NAAM), fase $FASE${PRE:+ (replica $NODE2)}, op $WRITER, apparaat $DEV (duurt ruim 3 minuten)"
  cmd_check "$V" fio || { vraag "Er ontbreekt iets (zie boven). Toch doorgaan?" || exit 1; }
  for n in $NODES; do
    $SSH "$n" "pkill -f '[v]mstat -n -w -t'" || true
    $SSH "$n" "nohup bash $REMOTE_SCRIPTS/resources.sh /tmp/res-${PRE}$V-$n.log > /dev/null 2>&1 < /dev/null &" && groen "resources.sh loopt op $n"
  done
  sleep 2
  $SSH "$WRITER" "sudo DEV=$DEV fio --output-format=json --output=/tmp/fio-${PRE}$V.json $REMOTE_SCRIPTS/fio-jobs.fio" || rood "fio gaf een fout"
  for n in $NODES; do
    $SSH "$n" "pkill -f '[v]mstat -n -w -t'" || true
    scp -q -o BatchMode=yes "$n:/tmp/res-${PRE}$V-$n.log" "$RES/resources/" && groen "res-${PRE}$V-$n.log opgehaald"
  done
  scp -q -o BatchMode=yes "$WRITER:/tmp/fio-${PRE}$V.json" "$RES/fio/" && groen "fio-${PRE}$V.json opgehaald" || rood "fio-resultaat niet opgehaald"
}

# ---------- bunk.sh overzicht ----------
cmd_overzicht() {
  echo "Fase $FASE${PRE:+ (replica $NODE2)}"
  printf "%-4s %-18s %-10s %-10s\n" "" "" "S1" "S2"
  for V in V0 V1 V2 V3 V4; do
    [ "$FASE" = B ] && { [ "$V" = V0 ] || [ "$V" = V4 ]; } && continue
    variant "$V"
    local s1 s2
    s1=$(ls -d "$RES/${PRE}$V-S1-r"* 2>/dev/null | wc -l); s2=$(ls -d "$RES/${PRE}$V-S2-r"* 2>/dev/null | wc -l)
    [ "$V" = V0 ] && s2="n.v.t." || s2="$s2/3"
    printf "%-4s %-18s %-10s %-10s\n" "$V" "$NAAM" "$s1/3" "$s2"
  done
  echo; echo "fio: $(ls "$RES/fio" 2>/dev/null | tr '\n' ' ')"
}

case "${1:-}" in
  test) shift; cmd_test "$@" ;;
  fio) shift; cmd_fio "$@" ;;
  verify) shift; [ $# -eq 3 ] || fout "gebruik: bunk.sh verify <run-map> <node> <apparaat>"; doe_verify "$@" ;;
  overzicht) cmd_overzicht ;;
  check) shift; [ $# -ge 1 ] || fout "gebruik: bunk.sh check <V0-V4>"; cmd_check "$1" fio ;;
  *) sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
