#!/usr/bin/env python3
"""Turn collect.py's events into proposed timetracker entries, one per billing rate per day.

Each day with billable activity gets the mapping's day_hours, split across the
billing rates its repositories map to in proportion to each repository's
active time, and rounded to the mapping's increment so the day's entries
always sum to the day's total. A day of the week listed in measured_days gets
its measured time instead of day_hours: the union of the billable
repositories' Claude Code working intervals from collect.py's activity.tsv,
so parallel sessions count once, rounded to the nearest increment. Events
outside sessions add nothing to a measured day's total; their repositories
still share it through the split. A day of the week in minimum_days is
measured the same way but gets at least day_hours, for work the sessions
cannot see. A date in holidays is measured the same
way, and an entry on holiday_rate tops the day up to day_hours, so a holiday
with no work in the --since/--until range gets day_hours of holiday time.

A repository's active time is its share of the day's billable session
timeline from activity.tsv: each stretch of time is divided equally among the
repositories with a session working in it, so two parallel repositories get
half each and three get a third each, and the shares add up to the merged
total with nothing counted twice. A repository with no session activity that
day counts EVENT_MINUTES per event instead, so commits made inside a session
are not counted twice. Excluded repositories -- named in exclude.repos, or starting
with an exclude.prefixes entry -- are dropped before the split.

Writes --out as JSON: a list of {date, billing_rate, label, hours, repos,
minutes}, sorted by date and rate. Notes are written by the skill, not here.

Exit codes: 0 entries written; 2 the mapping or events file is invalid;
3 some repositories have no mapping -- each is printed to stderr as
`unmapped: <repo>` and nothing is written.

Usage:
  allocate.py --since 2026-11-01 --until 2026-11-30 --events events.tsv \
              --activity activity.tsv --mapping billing.toml --out entries.json
"""

import argparse
import collections
import csv
import datetime as dt
import itertools
import json
import re
import sys
import tomllib
from decimal import ROUND_HALF_UP, Decimal
from pathlib import Path

EVENT_MINUTES = 15
WEEKDAYS = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")
ACTIVE = re.compile(r"\bactive=(\d+)m\b")
EXIT_INVALID = 2
EXIT_UNMAPPED = 3


class InvalidInputError(ValueError):
    """The mapping or events file does not have the shape this script needs."""


def load_mapping(path: Path) -> dict:
    """Read and validate billing.toml: day_hours, increment, rates, exclude, measured days and holidays."""
    try:
        data = tomllib.loads(path.read_text())
    except (OSError, tomllib.TOMLDecodeError) as exc:
        raise InvalidInputError(f"{path}: {exc}") from exc
    day_hours = Decimal(str(data.get("day_hours", "")) or "0")
    increment = Decimal(str(data.get("increment", "")) or "0")
    if day_hours <= 0 or increment <= 0 or day_hours % increment:
        raise InvalidInputError(f"{path}: day_hours and increment must be positive, increment dividing day_hours")
    rates = data.get("rates")
    if not isinstance(rates, dict):
        raise InvalidInputError(f"{path}: [rates] table is missing")
    for repo, rate in rates.items():
        if not (isinstance(rate, dict) and isinstance(rate.get("id"), int) and isinstance(rate.get("label"), str)):
            raise InvalidInputError(f"{path}: rate for {repo} needs an integer id and a string label")
    exclude = data.get("exclude") or {}
    excluded, prefixes = exclude.get("repos", []), exclude.get("prefixes", [])
    for name, value in (("repos", excluded), ("prefixes", prefixes)):
        if not (isinstance(value, list) and all(isinstance(item, str) and item for item in value)):
            raise InvalidInputError(f"{path}: exclude.{name} must be a list of non-empty strings")
    overlap = {repo for repo in rates if repo in excluded or repo.startswith(tuple(prefixes))}
    if overlap:
        raise InvalidInputError(f"{path}: repositories both mapped and excluded: {', '.join(sorted(overlap))}")
    measured, minimum = data.get("measured_days", []), data.get("minimum_days", [])
    for name, value in (("measured_days", measured), ("minimum_days", minimum)):
        if not (isinstance(value, list) and set(value) <= set(WEEKDAYS)):
            raise InvalidInputError(f"{path}: {name} must list day names from {', '.join(WEEKDAYS)}")
    if set(measured) & set(minimum):
        raise InvalidInputError(f"{path}: a day cannot be in both measured_days and minimum_days")
    holidays = data.get("holidays", [])
    try:
        holiday_dates = {dt.date.fromisoformat(day) for day in holidays}
    except (TypeError, ValueError) as exc:
        raise InvalidInputError(f"{path}: holidays must be a list of YYYY-MM-DD dates") from exc
    holiday_rate = data.get("holiday_rate")
    if holiday_dates and not (
        isinstance(holiday_rate, dict)
        and isinstance(holiday_rate.get("id"), int)
        and isinstance(holiday_rate.get("label"), str)
    ):
        raise InvalidInputError(f"{path}: holidays need a holiday_rate with an integer id and a string label")
    if holiday_dates and holiday_rate["id"] in {rate["id"] for rate in rates.values()}:
        raise InvalidInputError(f"{path}: holiday_rate must not be a rate repositories are billed to")
    return {
        "holidays": holiday_dates,
        "holiday_rate": holiday_rate,
        "measured_days": set(measured),
        "minimum_days": set(minimum),
        "day_hours": day_hours,
        "increment": increment,
        "rates": rates,
        "exclude": set(excluded),
        "exclude_prefixes": tuple(prefixes),
    }


def repo_minutes(events_path: Path) -> dict[str, dict[str, int]]:
    """Return each day's active minutes per repository."""
    sessions: dict[tuple[str, str], int] = collections.Counter()
    events: dict[tuple[str, str], int] = collections.Counter()
    try:
        with events_path.open(newline="") as handle:
            for row in csv.DictReader(handle, delimiter="\t"):
                key = (row["date"], row["repo"])
                match = ACTIVE.search(row["detail"] or "") if row["kind"] == "session" else None
                if match:
                    sessions[key] += int(match.group(1))
                else:
                    events[key] += 1
    except (OSError, KeyError, csv.Error) as exc:
        raise InvalidInputError(f"{events_path}: {exc}") from exc
    days: dict[str, dict[str, int]] = collections.defaultdict(dict)
    for date, repo in sessions.keys() | events.keys():
        minutes = sessions[(date, repo)] or events[(date, repo)] * EVENT_MINUTES
        if minutes:
            days[date][repo] = minutes
    return days


def load_activity(path: Path) -> dict[str, dict[str, list[tuple[dt.datetime, dt.datetime]]]]:
    """Return each day's working intervals per repository from activity.tsv."""
    days: dict[str, dict[str, list]] = collections.defaultdict(lambda: collections.defaultdict(list))
    try:
        with path.open(newline="") as handle:
            for row in csv.DictReader(handle, delimiter="\t"):
                start, end = dt.datetime.fromisoformat(row["start"]), dt.datetime.fromisoformat(row["end"])
                days[row["date"]][row["repo"]].append((start, end))
    except (OSError, KeyError, ValueError, TypeError, csv.Error) as exc:
        raise InvalidInputError(f"{path}: {exc}") from exc
    return days


def union_minutes(intervals: list[tuple[dt.datetime, dt.datetime]]) -> int:
    """Whole minutes covered by the intervals, each moment counted once however many overlap it."""
    total, reach = dt.timedelta(), None
    for start, end in sorted(intervals):
        if reach is None or start >= reach:
            total += end - start
            reach = end
        elif end > reach:
            total += end - reach
            reach = end
    return int(total.total_seconds() // 60)


def shared_minutes(intervals: dict[str, list[tuple[dt.datetime, dt.datetime]]]) -> dict[str, Decimal]:
    """Each repository's minutes when every stretch of time is split equally among the repositories working in it."""
    points = sorted({moment for spans in intervals.values() for span in spans for moment in span})
    shares: dict[str, Decimal] = collections.defaultdict(Decimal)
    for start, end in itertools.pairwise(points):
        working = [repo for repo, spans in intervals.items() if any(a <= start and end <= b for a, b in spans)]
        for repo in working:
            shares[repo] += Decimal((end - start).total_seconds()) / 60 / len(working)
    return shares


def measured_units(intervals: dict[str, list], mapping: dict) -> int:
    """A measured day's total in increments: billable session time with parallel sessions counted once."""
    covered = [interval for repo, spans in intervals.items() if not is_excluded(repo, mapping) for interval in spans]
    exact = Decimal(union_minutes(covered)) / 60 / mapping["increment"]
    return int(exact.to_integral_value(rounding=ROUND_HALF_UP))


def split(weights: dict[int, Decimal], units: int) -> dict[int, int]:
    """Split units across keys in proportion to weight by largest remainder; keys that get 0 are dropped."""
    total = sum(weights.values())
    exact = {key: Decimal(units * weight) / total for key, weight in weights.items()}
    shares = {key: int(value) for key, value in exact.items()}
    # Ties go to the larger weight, then the lower rate id, so a run is repeatable.
    order = sorted(weights, key=lambda key: (-(exact[key] - shares[key]), -weights[key], key))
    for key in order[: units - sum(shares.values())]:
        shares[key] += 1
    return {key: share for key, share in shares.items() if share}


def is_excluded(repo: str, mapping: dict) -> bool:
    """Whether a repository is never billed: named in exclude.repos or starting with an exclude.prefixes entry."""
    return repo in mapping["exclude"] or repo.startswith(mapping["exclude_prefixes"])


def entry(date: str, rate: dict, units: int, mapping: dict, repos: list[str], minutes: int) -> dict:
    """One proposed timetracker entry."""
    return {
        "date": date,
        "billing_rate": rate["id"],
        "label": rate["label"],
        "hours": f"{units * mapping['increment']:.2f}",
        "repos": repos,
        "minutes": minutes,
    }


def allocate(
    days: dict[str, dict[str, int]],
    activity: dict[str, dict[str, list]],
    mapping: dict,
    span: tuple[dt.date, dt.date],
) -> tuple[list[dict], list[str]]:
    """Return the proposed entries for the dates in span and the repositories that have no mapping."""
    rates = mapping["rates"]
    unmapped = sorted(
        {repo for repos in days.values() for repo in repos if repo not in rates and not is_excluded(repo, mapping)}
    )
    if unmapped:
        return [], unmapped
    day_units = int(mapping["day_hours"] / mapping["increment"])
    holidays = {f"{day}" for day in mapping["holidays"] if span[0] <= day <= span[1]}
    entries = []
    for date in sorted(days.keys() | holidays):
        holiday = date in holidays
        weekday = WEEKDAYS[dt.date.fromisoformat(date).weekday()]
        if holiday or weekday in mapping["measured_days"]:
            units = measured_units(activity.get(date, {}), mapping)
        elif weekday in mapping["minimum_days"]:
            units = max(day_units, measured_units(activity.get(date, {}), mapping))
        else:
            units = day_units
        billable = {
            repo: spans for repo, spans in activity.get(date, {}).items() if spans and not is_excluded(repo, mapping)
        }
        shared = shared_minutes(billable)
        by_rate: dict[int, Decimal] = collections.defaultdict(Decimal)
        repos_of: dict[int, list[str]] = collections.defaultdict(list)
        rate_of: dict[int, dict] = {}
        for repo, minutes in sorted(days.get(date, {}).items()):
            if is_excluded(repo, mapping):
                continue
            rate_id = rates[repo]["id"]
            by_rate[rate_id] += shared[repo] if repo in billable else Decimal(minutes)
            repos_of[rate_id].append(repo)
            rate_of[rate_id] = rates[repo]
        work = split(by_rate, units) if by_rate else {}
        for rate_id, share in sorted(work.items()):
            minutes = int(by_rate[rate_id].to_integral_value(rounding=ROUND_HALF_UP))
            entries.append(entry(date, rate_of[rate_id], share, mapping, repos_of[rate_id], minutes))
        top_up = day_units - sum(work.values())
        if holiday and top_up > 0:
            entries.append(entry(date, mapping["holiday_rate"], top_up, mapping, [], 0))
    entries.sort(key=lambda item: (item["date"], item["billing_rate"]))
    return entries, []


def main() -> None:
    """Parse arguments, allocate, and write the entries or report unmapped repositories."""
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--since", required=True, type=dt.date.fromisoformat, help="first day, YYYY-MM-DD")
    parser.add_argument("--until", required=True, type=dt.date.fromisoformat, help="last day, YYYY-MM-DD (inclusive)")
    parser.add_argument("--events", required=True, type=Path, help="events.tsv from collect.py")
    parser.add_argument("--activity", required=True, type=Path, help="activity.tsv from collect.py")
    parser.add_argument("--mapping", required=True, type=Path, help="billing.toml")
    parser.add_argument("--out", required=True, type=Path, help="where to write entries.json")
    args = parser.parse_args()
    try:
        mapping = load_mapping(args.mapping)
        span = (args.since, args.until)
        entries, unmapped = allocate(repo_minutes(args.events), load_activity(args.activity), mapping, span)
    except InvalidInputError as exc:
        print(f"invalid input: {exc}", file=sys.stderr)
        sys.exit(EXIT_INVALID)
    if unmapped:
        for repo in unmapped:
            print(f"unmapped: {repo}", file=sys.stderr)
        sys.exit(EXIT_UNMAPPED)
    args.out.write_text(json.dumps(entries, indent=2) + "\n")
    for entry in entries:
        print(f"{entry['date']}  {entry['hours']:>5}  {entry['label']}  ({', '.join(entry['repos'])})")


if __name__ == "__main__":
    main()
