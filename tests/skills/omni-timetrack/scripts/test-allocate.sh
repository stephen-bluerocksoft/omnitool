#!/usr/bin/env bash
# Omnitool - Tests for skills/omni-timetrack/scripts/allocate.py
#
# Checks how a day's hours are split across billing rates: proportional
# rounding that always sums to the day, repeatable ties, excluded and
# unmapped repositories, repositories that share a rate, the per-event
# fallback when a repository had no session, and an invalid mapping.
#
# Usage: make test

set -e
set -o pipefail
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
ALLOCATE="$REPO_DIR/skills/omni-timetrack/scripts/allocate.py"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

failures=0
count=0

record() {
    count=$((count + 1))
    if [ "$1" = "$2" ]; then
        echo "  ok    $3"
    else
        echo "  FAIL  $3"
        echo "        expected: $1"
        echo "        got:      $2"
        failures=$((failures + 1))
    fi
}

cat >"$work/billing.toml" <<'EOF'
day_hours = 8
increment = 0.25

[rates]
"example/alpha" = { id = 10, label = "A - Alpha" }
"example/beta" = { id = 20, label = "B - Beta" }
"example/beta-docs" = { id = 20, label = "B - Beta" }
"example/gamma" = { id = 30, label = "C - Gamma" }

[exclude]
repos = ["local:side-project"]
EOF

# events <name> <rows...>: writes an events.tsv with a header; each row is
# date|kind|repo|detail.
events() {
    local file="$work/$1.tsv"
    shift
    printf 'date\ttime\tkind\trepo\tref\ttitle\tdetail\n' >"$file"
    local row date kind repo detail
    for row in "$@"; do
        IFS='|' read -r date kind repo detail <<<"$row"
        printf '%s\t09:00\t%s\t%s\tref\ttitle\t%s\n' "$date" "$kind" "$repo" "$detail" >>"$file"
    done
}

# run <name>: allocates <name>.tsv; prints "date rate hours" lines, or the
# exit code and stderr when it fails.
run() {
    local status=0
    python3 -I "$ALLOCATE" --events "$work/$1.tsv" --mapping "$work/billing.toml" \
        --out "$work/$1.json" >/dev/null 2>"$work/$1.err" || status=$?
    if [ "$status" -ne 0 ]; then
        echo "exit=$status $(tr '\n' ' ' <"$work/$1.err" | sed 's/ $//')"
        return
    fi
    python3 -I -c 'import json, sys
for e in json.load(open(sys.argv[1])):
    print(e["date"], e["billing_rate"], e["hours"], ",".join(e["repos"]))' "$work/$1.json" | tr '\n' ';'
}

echo "Proportional split by session active time"
events split \
    "2026-11-02|session|example/alpha|prompts=3 span=09:00-15:00 active=300m" \
    "2026-11-02|session|example/gamma|prompts=1 span=16:00-17:40 active=100m" \
    "2026-11-02|commit|example/alpha|sources=search" "2026-11-02|commit|example/alpha|sources=search" \
    "2026-11-02|commit|example/alpha|sources=search" "2026-11-02|commit|example/alpha|sources=search" \
    "2026-11-02|commit|example/alpha|sources=search" "2026-11-02|commit|example/alpha|sources=search" \
    "2026-11-02|commit|example/alpha|sources=search" "2026-11-02|commit|example/alpha|sources=search"
record "2026-11-02 10 6.00 example/alpha;2026-11-02 30 2.00 example/gamma;" "$(run split)" \
    "a 3:1 day splits 6 h and 2 h, and commits inside a session add nothing"

echo "Rounding always sums to the day"
events thirds \
    "2026-11-03|session|example/alpha|active=100m" \
    "2026-11-03|session|example/beta|active=100m" \
    "2026-11-03|session|example/gamma|active=100m"
got=$(run thirds)
record "2026-11-03 10 2.75 example/alpha;2026-11-03 20 2.75 example/beta;2026-11-03 30 2.50 example/gamma;" \
    "$got" "equal thirds round to 2.75 + 2.75 + 2.50, the lower rate ids taking the ties"

echo "A share that rounds to nothing is dropped"
events tiny \
    "2026-11-04|session|example/alpha|active=600m" \
    "2026-11-04|session|example/gamma|active=1m"
record "2026-11-04 10 8.00 example/alpha;" "$(run tiny)" "a one-minute repository gets no entry"

echo "Repositories that share a rate make one entry"
events shared \
    "2026-11-05|session|example/beta|active=60m" \
    "2026-11-05|session|example/beta-docs|active=60m"
record "2026-11-05 20 8.00 example/beta,example/beta-docs;" "$(run shared)" \
    "two repositories on one rate merge into a single 8 h entry"

echo "No session that day falls back to events"
events fallback \
    "2026-11-06|review|example/alpha|author=someone APPROVEDx1" \
    "2026-11-06|commit|example/gamma|sources=search" \
    "2026-11-06|commit|example/gamma|sources=search" \
    "2026-11-06|pr-comment|example/gamma|author=someone"
record "2026-11-06 10 2.00 example/alpha;2026-11-06 30 6.00 example/gamma;" "$(run fallback)" \
    "one event against three splits 2 h and 6 h"

echo "Excluded repositories never count"
events excluded \
    "2026-11-07|session|example/alpha|active=60m" \
    "2026-11-07|session|local:side-project|active=600m" \
    "2026-11-08|session|local:side-project|active=600m"
record "2026-11-07 10 8.00 example/alpha;" "$(run excluded)" \
    "the side project neither shrinks the day's split nor makes a day of its own"

echo "Unmapped repositories stop the run"
events unmapped \
    "2026-11-09|session|example/alpha|active=60m" \
    "2026-11-09|commit|example/unknown|sources=search"
record "exit=3 unmapped: example/unknown" "$(run unmapped)" "an unmapped repository is named and nothing is written"
record "no" "$([ -e "$work/unmapped.json" ] && echo yes || echo no)" "no entries file is left behind"

echo "Days with nothing billable"
events empty
record "" "$(run empty)" "no events make no entries"

echo "Invalid mapping"
cp "$work/billing.toml" "$work/good.toml"
sed -i.bak 's/^increment = 0.25$/increment = 3/' "$work/billing.toml"
got=$(run split)
record "exit=2" "${got%% *}" "an increment that does not divide the day is refused"
cp "$work/good.toml" "$work/billing.toml"
printf '\n"local:side-project" = { id = 10, label = "A - Alpha" }\n' >"$work/overlap.toml"
sed '/^\[exclude\]/,$d' "$work/good.toml" >"$work/billing.toml"
cat "$work/overlap.toml" >>"$work/billing.toml"
printf '[exclude]\nrepos = ["local:side-project"]\n' >>"$work/billing.toml"
got=$(run split)
record "exit=2" "${got%% *}" "a repository both mapped and excluded is refused"
cp "$work/good.toml" "$work/billing.toml"

echo ""
echo "$((count - failures))/$count passed"
[ "$failures" -eq 0 ]
