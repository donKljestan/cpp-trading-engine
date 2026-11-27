#!/usr/bin/env bash
# Runs every analysis that needs the raw capture, one day at a time, and writes the
# results where they will outlive the machine.
#
# Done before shutting a capture host down. Afterwards only these outputs remain, and
# re-running anything means restoring a snapshot and rebuilding, so it is cheaper to
# spend an hour now than an afternoon later.
#
# A day at a time because the capture compresses roughly ten to one: a fortnight
# expands to several times the size of the disk it is stored on.
#
#   deploy/perday.sh [output.txt]   (default: perday.txt in the repository root)

set -uo pipefail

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

mapfile -t days < <(find "$DATA" -name 'md-*.mdlog*' -printf '%f\n' |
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
    # The recorder shares this volume, and a full disk stops it writing. Headroom is
    # checked against the expanded size of the day, not against a fixed guess.
    day_mb=$(( $(du -c -m "$DATA"/md-"$day"-*.mdlog* 2>/dev/null | tail -1 | cut -f1) * 10 ))
    avail_mb=$(( $(df --output=avail -k "$DATA" | tail -1 | tr -d ' ') / 1024 ))
    reserve_mb=$(( ${LLT_SCRATCH_RESERVE_GB:-15} * 1024 ))

    if (( day_mb + reserve_mb > avail_mb )); then
        echo "skipping $day: needs about $(( day_mb / 1024 )) G expanded, only $(( avail_mb / 1024 )) G free" |
            tee -a "$OUT"
        continue
    fi

    WORK=$(mktemp -d)
    cp "$DATA"/md-"$day"-*.mdlog* "$WORK/" 2>/dev/null
    gunzip -q "$WORK"/*.gz 2>/dev/null

    if ! compgen -G "$WORK/*.mdlog" > /dev/null; then
        rm -rf "$WORK"
        continue
    fi

    {
        echo
        echo "================================================================"
        echo "day $day   ($(du -sh "$WORK" | cut -f1) expanded)"
        echo "================================================================"
        # The journal went with the server, so gaps can only be read from the data.
        "$REPLAY" "$WORK"/*.mdlog | grep -E 'TRUNCATED|records over|decoded:|gaps over'
        echo
        "$BACKTEST" "$WORK"/*.mdlog --all \
            --cancel-per-trade "$CANCEL_PER_TRADE" --buffer-bps "$BUFFER_BPS"
        # Re-measured per day: the cancellation ratio the whole conclusion rests on was
        # estimated from a single afternoon, and it may not be stable across regimes.
        "$QUEUE_PROBE" "$WORK"/*.mdlog
    } 2>&1 | tee -a "$OUT"

    rm -rf "$WORK"
done

echo | tee -a "$OUT"
echo "written to $OUT" | tee -a "$OUT"
