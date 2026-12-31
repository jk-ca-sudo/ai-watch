#!/bin/bash
# Soak test: watches a running AI Watch for hours and records its memory and processor use
# once a minute, so slow growth shows up. It only reads; it never touches the app.
#
#   scripts/soak.sh [hours] [output.csv]      (default: 8 hours, ~/Library/Logs/AIWatch/soak-<date>.csv)
#
# At the end it prints the first and last hour's averages and the peak. A healthy run has a
# last-hour memory average within a few MB of the first hour's.
set -uo pipefail
HOURS="${1:-8}"
OUT="${2:-$HOME/Library/Logs/AIWatch/soak-$(date +%Y%m%d-%H%M).csv}"
mkdir -p "$(dirname "$OUT")"
echo "time,pid,memory_mb,cpu_percent,threads" > "$OUT"
END=$(( $(date +%s) + HOURS * 3600 ))
echo "Soak test for $HOURS hours, writing $OUT"
while [ "$(date +%s)" -lt "$END" ]; do
    PID="$(pgrep -x AIWatch | head -1)"
    if [ -z "$PID" ]; then
        echo "$(date +%FT%T),,,," >> "$OUT"          # not running: an empty row marks the gap
    else
        # footprint is what Activity Monitor shows as Memory; fall back to resident size.
        MB="$(footprint "$PID" 2>/dev/null | awk '/phys_footprint:/ { v=$2; u=$3; if (u ~ /GB/) v*=1024; if (u ~ /KB/) v/=1024; printf "%.1f", v; exit }')"
        [ -z "$MB" ] && MB="$(ps -o rss= -p "$PID" | awk '{ printf "%.1f", $1/1024 }')"
        CPU="$(ps -o %cpu= -p "$PID" | tr -d ' ')"
        THREADS="$(ps -M -p "$PID" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')"
        echo "$(date +%FT%T),$PID,$MB,$CPU,$THREADS" >> "$OUT"
    fi
    sleep 60
done
awk -F, 'NR>1 && $3!="" { n++; mem[n]=$3; cpu[n]=$4; if ($3>peak) peak=$3; pids[$2]=1 }
END {
    if (n < 2) { print "Too few readings."; exit }
    h = (n < 120) ? int(n/2) : 60
    for (i=1;i<=h;i++) { a+=mem[i]; ac+=cpu[i] } ; for (i=n-h+1;i<=n;i++) { b+=mem[i]; bc+=cpu[i] }
    np=0; for (p in pids) np++
    printf "Readings: %d. Memory: first %d min average %.1f MB, last %d min average %.1f MB, peak %.1f MB.\n", n, h, a/h, h, b/h, peak
    printf "Processor: first %d min average %.1f%%, last %d min average %.1f%%. App restarts seen: %d.\n", h, ac/h, h, bc/h, np-1
}' "$OUT"
