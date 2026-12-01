#!/usr/bin/env bash
# Omnitool - Tests for skills/omni-timetrack/scripts/allocate.py
#
# Checks how a day's hours are split across billing rates: proportional
# rounding that always sums to the day, repeatable ties, excluded and
# unmapped repositories, repositories that share a rate, the per-event
# fallback when a repository had no session, measured days whose total is
# the union of working intervals, minimum days that never fall below the
# fixed day, holidays topped up with holiday time, and an invalid mapping.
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
prefixes = ["folder:/tmp/"]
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

# activity <name> <rows...>: writes <name>.activity.tsv; each row is
# date|repo|HH:MM|HH:MM, a working interval on that UTC day.
activity() {
    local file="$work/$1.activity.tsv"
    shift
    printf 'date\trepo\tstart\tend\n' >"$file"
    local row date repo start end
    for row in "$@"; do
        IFS='|' read -r date repo start end <<<"$row"
        printf '%s\t%s\t%sT%s:00+00:00\t%sT%s:00+00:00\n' "$date" "$repo" "$date" "$start" "$date" "$end" >>"$file"
    done
}

# run <name> [mapping]: allocates <name>.tsv with <name>.activity.tsv (empty
# when none was written) and billing.toml or the named mapping; prints
# "date rate hours" lines, or the exit code and stderr when it fails.
run() {
    local status=0
    [ -e "$work/$1.activity.tsv" ] || activity "$1"
    python3 -I "$ALLOCATE" --since 2026-11-01 --until 2026-11-30 \
        --events "$work/$1.tsv" --activity "$work/$1.activity.tsv" \
        --mapping "$work/${2:-billing}.toml" --out "$work/$1.json" >/dev/null 2>"$work/$1.err" || status=$?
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

echo "Excluded prefixes never count"
events prefixed \
    "2026-11-10|session|example/gamma|active=60m" \
    "2026-11-10|session|folder:/tmp/run-1/repo|active=300m" \
    "2026-11-10|session|folder:/tmp/run-2/repo|active=300m" \
    "2026-11-10|session|folder:/tmpfile|active=60m"
record "exit=3 unmapped: folder:/tmpfile" "$(run prefixed)" \
    "folders under the prefix are dropped, and a name merely sharing its letters is not"

echo "Unmapped repositories stop the run"
events unmapped \
    "2026-11-09|session|example/alpha|active=60m" \
    "2026-11-09|commit|example/unknown|sources=search"
record "exit=3 unmapped: example/unknown" "$(run unmapped)" "an unmapped repository is named and nothing is written"
record "no" "$([ -e "$work/unmapped.json" ] && echo yes || echo no)" "no entries file is left behind"

echo "Days with nothing billable"
events empty
record "" "$(run empty)" "no events make no entries"

echo "Measured days use the union of working time"
sed 's/^increment = 0.25$/increment = 0.25\nmeasured_days = ["Saturday", "Sunday"]/' "$work/billing.toml" >"$work/measured.toml"
events weekend \
    "2026-11-14|session|example/alpha|active=120m" \
    "2026-11-14|session|example/gamma|active=90m" \
    "2026-11-14|session|local:side-project|active=240m"
activity weekend \
    "2026-11-14|example/alpha|09:00|11:00" \
    "2026-11-14|example/gamma|10:00|11:30" \
    "2026-11-14|local:side-project|12:00|16:00"
record "2026-11-14 10 1.50 example/alpha;2026-11-14 30 1.00 example/gamma;" "$(run weekend measured)" \
    "overlapping sessions count once and an excluded repository adds nothing: 2.5 h split 3:2"

echo "Parallel sessions split their shared time"
events partial \
    "2026-11-21|session|example/alpha|active=180m" \
    "2026-11-21|session|example/beta|active=60m"
activity partial \
    "2026-11-21|example/alpha|09:00|12:00" \
    "2026-11-21|example/beta|11:00|12:00"
record "2026-11-21 10 2.50 example/alpha;2026-11-21 20 0.50 example/beta;" "$(run partial measured)" \
    "two repositories halve the hour they share: 2 h alone + 0.5 h, and 0.5 h"
events threeway \
    "2026-11-22|session|example/alpha|active=180m" \
    "2026-11-22|session|example/beta|active=180m" \
    "2026-11-22|session|example/gamma|active=60m"
activity threeway \
    "2026-11-22|example/alpha|09:00|12:00" \
    "2026-11-22|example/beta|09:00|12:00" \
    "2026-11-22|example/gamma|09:00|10:00"
record "2026-11-22 10 1.50 example/alpha;2026-11-22 20 1.25 example/beta;2026-11-22 30 0.25 example/gamma;" \
    "$(run threeway measured)" \
    "three repositories split their shared hour in thirds: 80, 80 and 20 minutes of 3 h"
events partial-weekday \
    "2026-11-17|session|example/alpha|active=180m" \
    "2026-11-17|session|example/beta|active=60m"
activity partial-weekday \
    "2026-11-17|example/alpha|09:00|12:00" \
    "2026-11-17|example/beta|11:00|12:00"
record "2026-11-17 10 6.75 example/alpha;2026-11-17 20 1.25 example/beta;" "$(run partial-weekday)" \
    "a fixed day is split by shared time too: 150 to 30 minutes of 8 h"
events weekdays \
    "2026-11-16|session|example/alpha|active=30m"
activity weekdays "2026-11-16|example/alpha|09:00|09:30"
record "2026-11-16 10 8.00 example/alpha;" "$(run weekdays measured)" "a day not listed keeps the fixed day"
events weekend-events \
    "2026-11-15|session|example/alpha|active=50m" \
    "2026-11-15|commit|example/gamma|sources=search" \
    "2026-11-15|commit|example/gamma|sources=search"
activity weekend-events "2026-11-15|example/alpha|09:00|09:50"
record "2026-11-15 10 0.50 example/alpha;2026-11-15 30 0.25 example/gamma;" "$(run weekend-events measured)" \
    "events outside sessions share the 50 session minutes (0.75 h) but add none"
events weekend-short \
    "2026-11-21|session|example/alpha|active=7m"
activity weekend-short "2026-11-21|example/alpha|09:00|09:07"
record "" "$(run weekend-short measured)" "a measured day that rounds to nothing makes no entry"

echo "Minimum days are measured but never below the fixed day"
sed 's/^increment = 0.25$/increment = 0.25\nminimum_days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday"]/' \
    "$work/billing.toml" >"$work/minimum.toml"
events minimum \
    "2026-11-16|session|example/alpha|active=180m" \
    "2026-11-17|session|example/alpha|active=600m" \
    "2026-11-18|commit|example/gamma|sources=search"
activity minimum \
    "2026-11-16|example/alpha|09:00|12:00" \
    "2026-11-17|example/alpha|08:00|18:00"
record "2026-11-16 10 8.00 example/alpha;2026-11-17 10 10.00 example/alpha;2026-11-18 30 8.00 example/gamma;" \
    "$(run minimum minimum)" \
    "3 h measured gets the 8 h minimum, 10 h measured keeps 10 h, a day with only events gets 8 h"

echo "Holidays are measured and topped up with holiday time"
holiday_keys='holidays = ["2026-11-24", "2026-11-26", "2026-11-27", "2026-12-25"]\nholiday_rate = { id = 90, label = "H - Holiday" }'
sed "s/^increment = 0.25\$/increment = 0.25\n$holiday_keys/" "$work/billing.toml" >"$work/holiday.toml"
events holiday \
    "2026-11-26|session|example/alpha|active=180m" \
    "2026-11-27|session|example/alpha|active=540m"
activity holiday \
    "2026-11-26|example/alpha|09:00|12:00" \
    "2026-11-27|example/alpha|08:00|17:00"
record "2026-11-24 90 8.00 ;2026-11-26 10 3.00 example/alpha;2026-11-26 90 5.00 ;2026-11-27 10 9.00 example/alpha;" \
    "$(run holiday holiday)" \
    "3 h worked gets 5 h holiday, 9 h worked gets none, no work gets 8 h, a holiday outside the range nothing"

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
sed 's#^prefixes = \["folder:/tmp/"\]$#prefixes = ["example/"]#' "$work/good.toml" >"$work/billing.toml"
got=$(run split)
record "exit=2" "${got%% *}" "a mapped repository under an excluded prefix is refused"
cp "$work/good.toml" "$work/billing.toml"
printf 'measured_days = ["Caturday"]\n' | cat - "$work/good.toml" >"$work/billing.toml"
got=$(run split)
record "exit=2" "${got%% *}" "an unknown day name in measured_days is refused"
printf 'measured_days = ["Saturday"]\nminimum_days = ["Saturday"]\n' | cat - "$work/good.toml" >"$work/billing.toml"
got=$(run split)
record "exit=2" "${got%% *}" "a day in both measured_days and minimum_days is refused"
printf 'holidays = ["2026-11-26"]\n' | cat - "$work/good.toml" >"$work/billing.toml"
got=$(run split)
record "exit=2" "${got%% *}" "holidays without a holiday_rate are refused"
printf 'holidays = ["26 November"]\nholiday_rate = { id = 90, label = "H" }\n' | cat - "$work/good.toml" >"$work/billing.toml"
got=$(run split)
record "exit=2" "${got%% *}" "a holiday that is not a YYYY-MM-DD date is refused"
printf 'holidays = ["2026-11-26"]\nholiday_rate = { id = 10, label = "A" }\n' | cat - "$work/good.toml" >"$work/billing.toml"
got=$(run split)
record "exit=2" "${got%% *}" "a holiday_rate that repositories are billed to is refused"
cp "$work/good.toml" "$work/billing.toml"

echo ""
echo "$((count - failures))/$count passed"
[ "$failures" -eq 0 ]
