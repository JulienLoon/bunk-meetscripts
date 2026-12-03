#!/usr/bin/env bash
# Logt elke seconde wat de techniek zelf over zijn toestand zegt (deelvraag 5).
# Gebruik: sudo statuslog.sh drbd|ceph|zfs > status.log
while true; do
  ts=$(date +%s.%N)
  case "$1" in
    drbd) out=$(cat /proc/drbd 2>&1 | tr '\n' ' ') ;;
    ceph) out=$(ceph health detail 2>&1 | tr '\n' ' ') ;;
    zfs)  out=$(zfs list -H -t snapshot -d 1 -o name,creation -s creation tank/test 2>&1 | tail -1) ;;
  esac
  echo "$ts $out"
  sleep 1
done
