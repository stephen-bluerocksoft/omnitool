#!/usr/bin/env python3
"""Turn collect.py's events into proposed timetracker entries, one per billing rate per day.

Each day with billable activity gets the mapping's day_hours, split across the
billing rates its repositories map to in proportion to each repository's
active time, and rounded to the mapping's increment so the day's entries
always sum to day_hours. A repository's active time is the `active=NNm` its
session rows report that day; a repository with no session activity that day
counts EVENT_MINUTES per event instead, so commits made inside a session are
not counted twice. Excluded repositories are dropped before the split.

Writes --out as JSON: a list of {date, billing_rate, label, hours, repos,
minutes}, sorted by date and rate. Notes are written by the skill, not here.

Exit codes: 0 entries written; 2 the mapping or events file is invalid;
3 some repositories have no mapping -- each is printed to stderr as
`unmapped: <repo>` and nothing is written.

Usage:
  allocate.py --events events.tsv --mapping billing.toml --out entries.json
"""

import argparse
import collections
import csv
import json
import re
import sys
import tomllib
from decimal import Decimal
from pathlib import Path

EVENT_MINUTES = 15
ACTIVE = re.compile(r"\bactive=(\d+)m\b")
EXIT_INVALID = 2
EXIT_UNMAPPED = 3


class InvalidInputError(ValueError):
    """The mapping or events file does not have the shape this script needs."""


def load_mapping(path: Path) -> dict:
    """Read and validate billing.toml: day_hours, increment, rates and exclude."""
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
    excluded = (data.get("exclude") or {}).get("repos", [])
    if not (isinstance(excluded, list) and all(isinstance(r, str) for r in excluded)):
        raise InvalidInputError(f"{path}: exclude.repos must be a list of repository names")
    overlap = set(excluded) & set(rates)
    if overlap:
        raise InvalidInputError(f"{path}: repositories both mapped and excluded: {', '.join(sorted(overlap))}")
    return {"day_hours": day_hours, "increment": increment, "rates": rates, "exclude": set(excluded)}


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


def split(weights: dict[int, int], units: int) -> dict[int, int]:
    """Split units across keys in proportion to weight by largest remainder; keys that get 0 are dropped."""
    total = sum(weights.values())
    exact = {key: Decimal(units * weight) / total for key, weight in weights.items()}
    shares = {key: int(value) for key, value in exact.items()}
    # Ties go to the larger weight, then the lower rate id, so a run is repeatable.
    order = sorted(weights, key=lambda key: (-(exact[key] - shares[key]), -weights[key], key))
    for key in order[: units - sum(shares.values())]:
        shares[key] += 1
    return {key: share for key, share in shares.items() if share}


def allocate(days: dict[str, dict[str, int]], mapping: dict) -> tuple[list[dict], list[str]]:
    """Return the proposed entries and the repositories that have no mapping."""
    rates, excluded = mapping["rates"], mapping["exclude"]
    unmapped = sorted({repo for repos in days.values() for repo in repos if repo not in rates and repo not in excluded})
    if unmapped:
        return [], unmapped
    units = int(mapping["day_hours"] / mapping["increment"])
    entries = []
    for date in sorted(days):
        by_rate: dict[int, int] = collections.Counter()
        repos_of: dict[int, list[str]] = collections.defaultdict(list)
        for repo, minutes in sorted(days[date].items()):
            if repo in excluded:
                continue
            rate_id = rates[repo]["id"]
            by_rate[rate_id] += minutes
            repos_of[rate_id].append(repo)
        if not by_rate:
            continue
        labels = {rates[repo]["id"]: rates[repo]["label"] for repo in days[date] if repo in rates}
        for rate_id, share in sorted(split(by_rate, units).items()):
            entries.append(
                {
                    "date": date,
                    "billing_rate": rate_id,
                    "label": labels[rate_id],
                    "hours": f"{share * mapping['increment']:.2f}",
                    "repos": repos_of[rate_id],
                    "minutes": by_rate[rate_id],
                }
            )
    return entries, []


def main() -> None:
    """Parse arguments, allocate, and write the entries or report unmapped repositories."""
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--events", required=True, type=Path, help="events.tsv from collect.py")
    parser.add_argument("--mapping", required=True, type=Path, help="billing.toml")
    parser.add_argument("--out", required=True, type=Path, help="where to write entries.json")
    args = parser.parse_args()
    try:
        entries, unmapped = allocate(repo_minutes(args.events), load_mapping(args.mapping))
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
