#!/usr/bin/env bash
# V5: back-up naar een andere node, in plaats van replicatie.
# Draait op de logger. Elke run verloopt precies hetzelfde:
#   1. schijf van node1 leegmaken (zodat elke back-up even groot is)
#   2. run A: node1 schrijft 30 s en stopt netjes
#   3. back-up: de hele schijf van node1, gecomprimeerd, naar node2 (tijd en grootte gemeten)
#   4. run B: node1 schrijft 30 s en krijgt dan een harde reset (S1, via run-test.sh)
#   5. terugzetten: de back-up op de schijf van node2 zetten (tijd gemeten = RTO van de opslag)
#   6. verify: run A hoort er helemaal te zijn (back-up werkt), run B helemaal weg
# Gebruik: ./v5.sh <herhaling>      bijv. ./v5.sh 1
# Begintoestand: de schijven bevatten daarna testdata; ssh node2 "rm -f /var/tmp/v5-backup.img.zst"
set -uo pipefail
R="${1:?Gebruik: ./v5.sh <herhaling>, bijv. ./v5.sh 1}"
DEV=/dev/vdb
LOGIP="${LOGGER_IP:-10.1.1.10}"
BAK=/var/tmp/v5-backup.img.zst
SSH="ssh -o ServerAliveInterval=1 -o ServerAliveCountMax=3 -o ConnectTimeout=5"
DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="$DIR/resultaten/V5-S1-r$R"
nu() { date +%s.%N; }
verschil() { python3 -c "print(f'{$2-$1:.1f}')"; }

if [ -d "$OUT" ]; then
  echo "$OUT bestaat al."; read -rp "Overschrijven? (j/n) " a; [ "$a" = j ] || exit 1
  mkdir -p "$DIR/resultaten/oude-metingen"; mv "$OUT" "$DIR/resultaten/oude-metingen/V5-S1-r$R-$(date +%Y%m%d-%H%M%S)"
fi
mkdir -p "$OUT"
exec > >(tee "$OUT/v5.log") 2>&1
echo "== V5 back-up, run $R  ($(date '+%F %T'))"

echo "-- controle vooraf"
for n in node1 node2; do
  $SSH $n true || { echo "$n niet bereikbaar"; exit 1; }
  $SSH $n "command -v zstd >/dev/null || sudo apt-get install -y -qq zstd" || { echo "zstd ontbreekt op $n"; exit 1; }
done

echo "-- 1. schijf van node1 leegmaken"
$SSH node1 "sudo blkdiscard -z $DEV" || { echo "leegmaken mislukt"; exit 1; }

echo "-- 2. run A: 30 s schrijven, netjes stoppen"
python3 "$DIR/logger.py" "$OUT/acks-A.csv" 9000 10 > "$OUT/logger-A.txt" 2>&1 &
LP=$!; sleep 1
$SSH node1 "sudo python3 ~/bunk-test/scripts/writer.py $DEV $LOGIP 9000 30" > "$OUT/writer-A.txt" 2>&1
wait $LP
ACK_A=$(tail -1 "$OUT/acks-A.csv" | cut -d, -f1)
RID_A=$(sed -n 's/^run-id \([0-9]*\).*/\1/p' "$OUT/writer-A.txt")
echo "run A: laatst bevestigd $ACK_A, run-id $RID_A"

echo "-- 3. back-up van node1 naar node2"
T0=$(nu)
$SSH node1 "sudo dd if=$DEV bs=4M iflag=direct status=none | zstd -1 -T0 -q" | $SSH node2 "cat > $BAK" \
  || { echo "back-up mislukt"; exit 1; }
T1=$(nu); echo "$T1" > "$OUT/backup-klaar-tijd.txt"
GROOTTE=$($SSH node2 "stat -c %s $BAK")
echo "back-up: $(verschil $T0 $T1) s, $((GROOTTE/1024/1024)) MiB gecomprimeerd"

echo "-- 4. run B: 30 s schrijven, dan harde reset van node1 (S1)"
"$DIR/run-test.sh" V5 S1 "$R" node1 node1 "$DEV" "$LOGIP"
ACK_B=$(tail -1 "$OUT/acks.csv" | cut -d, -f1)
RID_B=$(sed -n 's/^run-id \([0-9]*\).*/\1/p' "$OUT/writer.txt")
KILL=$(cat "$OUT/kill-tijd.txt")

echo "-- 5. back-up terugzetten op node2"
T2=$(nu)
$SSH node2 "zstd -dc -q $BAK | sudo dd of=$DEV bs=4M oflag=direct conv=fsync status=none" || { echo "terugzetten mislukt"; exit 1; }
T3=$(nu)

echo "-- 6. controleren op node2"
$SSH node2 "sudo python3 ~/bunk-test/scripts/verify.py $DEV $ACK_A $RID_A" > "$OUT/verify-A.txt"
$SSH node2 "sudo python3 ~/bunk-test/scripts/verify.py $DEV $ACK_B $RID_B" > "$OUT/verify.txt"
echo "run A (zat in de back-up):"; sed 's/^/  /' "$OUT/verify-A.txt"
echo "run B (na de back-up geschreven):"; sed 's/^/  /' "$OUT/verify.txt"

{
  echo "back-up duur (s):        $(verschil $T0 $T1)"
  echo "back-up grootte (MiB):   $((GROOTTE/1024/1024))"
  echo "terugzetten duur (s):    $(verschil $T2 $T3)"
  echo "RPO (s, back-up -> uitval): $(verschil $T1 $KILL)"
  echo "verloren blokken run B:  $(awk -F': *' '/verloren/{print $2}' "$OUT/verify.txt") van $((ACK_B+1))"
  echo "verloren blokken run A:  $(awk -F': *' '/verloren/{print $2}' "$OUT/verify-A.txt") (hoort 0 te zijn)"
  echo "detectie:                geen (een back-up merkt uitval niet op)"
} | tee "$OUT/v5-samenvatting.txt"

echo "-- wachten tot node1 weer terug is"
for i in $(seq 1 60); do $SSH node1 true 2>/dev/null && { echo "node1 is terug"; break; }; sleep 5; done
