#!/usr/bin/env bash
# Turns ~/daily.log into the only question that matters after a long capture:
# not what a symbol earned in total, but in how many separate readings it earned
# anything at all.
#
# A single large day can carry a losing symbol to a positive total. Consistency
# cannot be faked that way, which is why the count is reported before the sum.
#
#   deploy/summarise.sh [~/daily.log] [fee_bps_per_side]

set -uo pipefail

LOG="${1:-$HOME/daily.log}"
FEE="${2:-2.0}"

if [[ ! -r "$LOG" ]]; then
    echo "cannot read $LOG" >&2
    exit 1
fi

awk -v fee="$FEE" '
/^llt daily/ { ++readings; next }

# symbol fills cap_bps net adv blocked
/^[A-Z0-9]+USDT[ \t]+[0-9]+[ \t]/ {
    sym = $1
    seen[sym]++
    fills[sym]  += $2
    netsum[sym] += $4
    capsum[sym] += $3
    if ($3 > fee) above[sym]++
    if ($4 > 0)   won[sym]++
    caps[sym] = caps[sym] " " $3
}

END {
    if (readings == 0) {
        print "no daily entries found in the log"
        exit 1
    }
    printf "\n%d readings, fee %.1f bps per side\n\n", readings, fee
    printf "%-13s %8s %9s %9s %9s %11s %10s\n",
           "symbol", "readings", "above fee", "net > 0", "med cap", "total fills", "total net"
    printf "%s\n", "---------------------------------------------------------------------------"

    for (s in seen) {
        n = split(caps[s], v, " ")
        # insertion sort, a dozen values at most
        for (i = 2; i <= n; i++) {
            x = v[i] + 0
            for (j = i - 1; j >= 1 && v[j] + 0 > x; j--) v[j + 1] = v[j]
            v[j + 1] = x
        }
        med = (n % 2) ? v[int(n / 2) + 1] + 0 : (v[n / 2] + v[n / 2 + 1]) / 2.0

        score[s] = (above[s] + 0) / seen[s]
        line[s] = sprintf("%-13s %8d %5d/%-3d %5d/%-3d %9.2f %11d %10.3f",
                          s, seen[s], above[s] + 0, seen[s], won[s] + 0, seen[s],
                          med, fills[s], netsum[s])
    }

    # Ranked by how often the edge cleared the fee, not by what it totalled.
    remaining = length(score)
    for (i = 0; i < remaining; i++) {
        best = ""; top = -1
        for (s in score) {
            if (score[s] > top) { top = score[s]; best = s }
        }
        if (best == "") break
        print line[best]
        delete score[best]
    }

    print ""
    print "above fee is the column to read. a symbol that cleared the fee in a"
    print "minority of readings has no edge, whatever its total says."
}
' "$LOG"
