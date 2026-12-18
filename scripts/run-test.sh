#!/usr/bin/env bash
# Draait op de logger-VM. Start een uitvaltest en zet een node hard uit.
# Vereist: SSH-sleutel van de logger naar de nodes en sudo zonder wachtwoord op de nodes.
# Gebruik: run-test.sh <variant> <scenario> <herhaling> <schrijfnode> <uit-te-zetten-node> <apparaat> <logger-ip>
# S1: uit-te-zetten-node = schrijfnode.  S2: uit-te-zetten-node = een replica.
set -uo pipefail
V=$1 S=$2 R=$3 NODE=$4 KILL=$5 DEV=$6 LOGIP=$7
SSH="ssh -o ServerAliveInterval=1 -o ServerAliveCountMax=3 -o ConnectTimeout=5"
DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="$DIR/resultaten/${RUN_PRE:-}${V}-${S}-r${R}"; mkdir -p "$OUT"   # RUN_PRE="B-" in fase B (zet bunk.sh)
python3 "$DIR/logger.py" "$OUT/acks.csv" 9000 > "$OUT/logger.txt" 2>&1 &
LOGPID=$!
sleep 1
$SSH "$NODE" "sudo python3 ~/bunk-test/scripts/writer.py $DEV $LOGIP 9000 600" > "$OUT/writer.txt" 2>&1 &
WPID=$!
sleep 30                                   # 30 s schrijven, dan de stekker eruit
date +%s.%N > "$OUT/kill-tijd.txt"
# sysrq 'b' = directe reset: geen sync, geen nette afsluiting van apparaten (zoals een stroomstoring).
# (sysrq 'o' sluit eerst nog apparaten af; DRBD kan dan nog 'Diskless' melden en dat geeft te mooie resultaten.)
timeout 5 $SSH "$KILL" "sudo sh -c 'echo 1 > /proc/sys/kernel/sysrq; echo b > /proc/sysrq-trigger'" || true
# Optioneel (bunk.sh zet dit): direct na de kill iets op de overlevende node doen,
# bijvoorbeeld de uitgevallen node afschermen (fencing) zodat die na zijn herstart niets meer stuurt.
if [ -n "${NA_KILL_NODE:-}" ] && [ -n "${NA_KILL_CMD:-}" ]; then
  $SSH "$NA_KILL_NODE" "$NA_KILL_CMD" && date +%s.%N > "$OUT/fence-tijd.txt" || echo "LET OP: afschermen op $NA_KILL_NODE mislukt"
fi
if [ "$KILL" != "$NODE" ]; then
  sleep 60; $SSH "$NODE" "sudo pkill -f '[w]riter.py'" || true
fi
wait $LOGPID || true
kill $WPID 2>/dev/null || true
echo "laatst bevestigd: $(tail -1 "$OUT/acks.csv" | cut -d, -f1)" | tee "$OUT/samenvatting.txt"
python3 "$DIR/analyse.py" "$OUT/acks.csv" - "$OUT/kill-tijd.txt" | tee "$OUT/analyse.txt"
echo "Tip: bunk.sh test $V $S $R doet failover, verify, statuslog en resync automatisch."
