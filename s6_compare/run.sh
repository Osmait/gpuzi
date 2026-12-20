#!/bin/bash
# run.sh GUI_BENCH OUT ROUNDS FRAMEWORKS...: runs both scenarios of gui-bench in rounds: the app with
# 3,000 rows and the list with its own sizes, 10,000 and 1,000,000. The order
# of the frameworks turns each round, and a pass starts only when the computer is at least 88% idle.
set -u
bench=$1; out=$2; rounds=$3; shift 3; frameworks=("$@"); n=${#frameworks[@]}

quiet() {
    for _ in $(seq 40); do
        read -r _ u n0 s i1 w _ < /proc/stat; t1=$((u + n0 + s + i1 + w)); sleep 3
        read -r _ u n0 s i2 w _ < /proc/stat; t2=$((u + n0 + s + i2 + w))
        [ $((100 * (i2 - i1) / (t2 - t1))) -ge 88 ] && return 0
    done
    return 1
}

for ((r = 0; r < rounds; r++)); do
    for ((i = 0; i < n; i++)); do
        f=${frameworks[$(((i + r) % n))]}
        quiet || { echo "$f round $((r + 1)): skipped, the computer was busy"; continue; }
        (cd "$bench" && runner/target/release/gui-bench --keep-latest --scenarios app \
            --frameworks "$f" --rows 3000 --allow-noisy-host \
            --out "results/$out/round-$((r + 1))/$f") 2>&1 | tail -1
        (cd "$bench" && runner/target/release/gui-bench --keep-latest --scenarios list \
            --frameworks "$f" --allow-noisy-host \
            --out "results/$out/round-$((r + 1))/$f") 2>&1 | tail -1
    done
done
