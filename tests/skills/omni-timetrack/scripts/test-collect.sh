#!/usr/bin/env bash
# Omnitool - Tests for skills/omni-timetrack/scripts/collect.py
#
# Checks active_minutes, which turns a repository's session rows for a day
# into working minutes: gaps between rows count up to a cap, so a session
# left open overnight does not read as a working day.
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

echo ""
echo "$((count - failures))/$count passed"
[ "$failures" -eq 0 ]
