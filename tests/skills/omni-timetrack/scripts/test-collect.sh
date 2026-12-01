#!/usr/bin/env bash
# Omnitool - Tests for skills/omni-timetrack/scripts/collect.py
#
# Checks active_minutes and active_intervals, which turn a repository's
# session rows for a day into working time: gaps between rows count up to a
# cap, so a session left open overnight does not read as a working day; and
# is_interactive, which leaves out sessions a program started.
#
# Usage: make test

set -e
set -o pipefail
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
SCRIPTS="$REPO_DIR/skills/omni-timetrack/scripts"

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

# minutes <HH:MM...>: active_minutes of those times on one day, in any order.
minutes() {
    python3 -I -B - "$SCRIPTS" "$@" <<'EOF'
import datetime as dt
import sys

sys.path.insert(0, sys.argv[1])
from collect import active_minutes

day = dt.datetime(2026, 11, 2, tzinfo=dt.timezone.utc)
moments = [day.replace(hour=int(t[:2]), minute=int(t[3:])) for t in sys.argv[2:]]
print(active_minutes(moments))
EOF
}

echo "active_minutes"
record "0" "$(minutes)" "no rows is no time"
record "0" "$(minutes 09:00)" "a single row is no time"
record "25" "$(minutes 09:00 09:10 09:25)" "gaps under the cap count in full"
record "15" "$(minutes 09:00 17:00)" "a long pause counts only the 15-minute cap"
record "20" "$(minutes 09:05 09:00 13:00)" "rows out of order are sorted first"

# intervals <HH:MM...>: active_intervals of those times, as start-end pairs.
intervals() {
    python3 -I -B - "$SCRIPTS" "$@" <<'EOF'
import datetime as dt
import sys

sys.path.insert(0, sys.argv[1])
from collect import active_intervals

day = dt.datetime(2026, 11, 2, tzinfo=dt.timezone.utc)
moments = [day.replace(hour=int(t[:2]), minute=int(t[3:])) for t in sys.argv[2:]]
print(" ".join(f"{a:%H:%M}-{b:%H:%M}" for a, b in active_intervals(moments)))
EOF
}

echo "active_intervals"
record "" "$(intervals 09:00)" "a single row is no interval"
record "09:00-09:25" "$(intervals 09:00 09:10 09:25)" "close rows join into one interval"
record "09:00-09:15 17:00-17:05" "$(intervals 09:00 17:00 17:05)" "a long pause ends the interval at the cap"
record "09:00-09:10" "$(intervals 09:05 09:00 09:10 09:10)" "rows out of order and repeated rows are handled"

# interactive <json row>: is_interactive of that transcript row.
interactive() {
    python3 -I -B - "$SCRIPTS" "$1" <<'EOF'
import json
import sys

sys.path.insert(0, sys.argv[1])
from collect import is_interactive

print(is_interactive(json.loads(sys.argv[2])))
EOF
}

echo "is_interactive"
record "True" "$(interactive '{"entrypoint": "claude-desktop"}')" "a desktop session counts"
record "True" "$(interactive '{"entrypoint": "cli"}')" "a terminal session counts"
record "True" "$(interactive '{}')" "a row from before entrypoints were recorded counts"
record "False" "$(interactive '{"entrypoint": "sdk-py"}')" "a Python Agent SDK run is left out"
record "False" "$(interactive '{"entrypoint": "sdk-cli"}')" "an Agent SDK CLI run is left out"

echo ""
echo "$((count - failures))/$count passed"
[ "$failures" -eq 0 ]
