#!/usr/bin/env bash
# Runs the analyses that need the raw capture, one day at a time, into one results file.
# The tools read the .mdlog.gz files directly, so nothing is expanded to disk.
#
#   deploy/perday.sh [output.txt]   (default: perday.txt in the repository root)

set -uo pipefail

# Files sort chronologically only if names compare bytewise.
export LC_ALL=C

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO="${LLT_REPO:-$(dirname "$SCRIPT_DIR")}"
DATA="${LLT_DATA_DIR:-$HOME/data}"
OUT="${1:-$REPO/perday.txt}"
CANCEL_PER_TRADE="${LLT_CANCEL_PER_TRADE:-6}"
BUFFER_BPS="${LLT_BUFFER_BPS:-2}"

BACKTEST="$REPO/build/release/backtest"
QUEUE_PROBE="$REPO/build/release/queue_probe"
REPLAY="$REPO/build/release/md_replay"

for tool in "$BACKTEST" "$QUEUE_PROBE" "$REPLAY"; do
    [[ -x "$tool" ]] || { echo "missing $tool; run ./build.sh release" >&2; exit 1; }
done

mapfile -t days < <(find "$DATA" -maxdepth 1 -name 'md-*.mdlog*' -printf '%f\n' |
                    sed -n 's/^md-\([0-9]\{8\}\)-.*/\1/p' | sort -u)

if [[ "${#days[@]}" -eq 0 ]]; then
    echo "no captures found in $DATA" >&2
    exit 1
fi

{
    echo "per-day analysis of $DATA"
    echo "generated $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    echo "${#days[@]} days, cancel per trade $CANCEL_PER_TRADE, buffer $BUFFER_BPS bps"
} | tee "$OUT"

for day in "${days[@]}"; do
    files=("$DATA"/md-"$day"-*.mdlog*)

    {
        echo
        echo "================================================================"
        echo "day $day   (${#files[@]} files, $(du -ch "${files[@]}" | tail -1 | cut -f1) compressed)"
        echo "================================================================"

        # md_replay prints one line per file it opened, so a day read in part cannot
        # pass for a whole one. The journal went with the server, so gaps in the capture
        # are only visible here.
        replay=$("$REPLAY" "${files[@]}" 2>&1)
        opened=$(grep -cE '^[^ ]+\.mdlog(\.gz)? +[0-9]+ records' <<< "$replay")
        grep -E 'TRUNCATED|cannot read|records over|decoded:|gaps over' <<< "$replay"
        if [[ "$opened" -ne "${#files[@]}" ]]; then
            echo "!! read $opened of ${#files[@]} files, so this day is incomplete"
        fi

        echo
        "$BACKTEST" "${files[@]}" --all \
            --cancel-per-trade "$CANCEL_PER_TRADE" --buffer-bps "$BUFFER_BPS"
        "$QUEUE_PROBE" "${files[@]}"
    } 2>&1 | tee -a "$OUT"
done

echo | tee -a "$OUT"
echo "written to $OUT" | tee -a "$OUT"
