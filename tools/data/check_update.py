"""Offline v2 update preflight. Pass the snapshot used for ?since as the second file."""

import argparse
import json
from datetime import date, datetime, time, timedelta, timezone
from pathlib import Path
from uuid import UUID
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from validate import check, invalid_number, unique_object


def uid(text):
    check(type(text) is str, "expected UUID string")
    value = UUID(text)
    check(value.int and str(value) == text.lower(), "expected nonzero hyphenated UUID")
    return str(value)


def instant(day, clock, zone):
    local = datetime.combine(day, time.fromisoformat(clock))
    check(len(clock) == 8 and local.tzinfo is None and local.time().isoformat() == clock, "invalid local time")
    candidates = set()
    for fold in (0, 1):
        utc = local.replace(tzinfo=zone, fold=fold).astimezone(timezone.utc)
        if utc.astimezone(zone).replace(tzinfo=None) == local:
            candidates.add(utc)
    check(len(candidates) == 1, "ambiguous or missing local time")
    return candidates.pop()


def sport(row):
    check(row.get("isPublic", True) is True, "nonpublic activity")
    codes = []
    for field in ("roles", "classes"):
        values = row.get(field, [])
        check(type(values) is list and all(type(v) is str and v == v.strip()
              and 1 <= len(v) <= 64 for v in values), f"invalid {field}")
        check(values == sorted(set(values)), f"duplicate or unordered {field}")
        codes.append(tuple(values))
    kind, venue = row.get("kind", "other"), row.get("venue", "")
    check(type(kind) is str and kind == kind.strip() and 1 <= len(kind) <= 64, "invalid kind")
    check(type(venue) is str and venue == venue.strip() and len(venue) <= 160, "invalid venue")
    return kind, venue, *codes


def snapshot(doc):
    check(type(doc["schemaVersion"]) is int and doc["schemaVersion"] == 2, "wrong schema")
    check(type(doc["version"]) is int and doc["version"] > 0, "invalid version")
    check(all(type(doc[k]) is str and doc[k].strip() for k in ("series", "stage")), "missing label")
    day = date.fromisoformat(doc["day"])
    check(day.isoformat() == doc["day"], "invalid date")
    zone = ZoneInfo(doc["zone"])
    indexed = {}
    check(type(doc["rows"]) is list and doc["rows"], "missing sessions")
    for row in doc["rows"]:
        key = uid(row["id"])
        check(key not in indexed, "duplicate session UUID")
        check(type(row["title"]) is str and row["title"].strip(), "missing session title")
        check(type(row["next_day"]) is bool, "invalid next_day")
        check(type(row["minutes"]) is int and row["minutes"] > 0, "invalid duration")
        start = instant(day, row["start"], zone)
        end = instant(day + timedelta(days=row["next_day"]), row["end"], zone)
        check((end - start).total_seconds() == 60 * row["minutes"], "duration mismatch")
        indexed[key] = (doc["day"], doc["zone"], row["title"], start, end, sport(row))
    return uid(doc["id"]), uid(doc["versionId"]), indexed


def validate_update(current, previous=None):
    """Check a full response against the prior snapshot, without modifying either."""
    publication, release, rows = snapshot(current)
    old = {}
    changed = True
    if previous is not None:
        prior_publication, prior_release, old = snapshot(previous)
        check(publication == prior_publication, "different schedule")
        changed = release != prior_release
        if changed:
            check(current["version"] > previous["version"], "stale or conflicting revision")
        else:
            check(old == rows and all(current[k] == previous[k] for k in
                  ("version", "series", "stage")), "mutated revision")
    check(current["changed"] is changed, "wrong update flag")
    expected = {
        "added": rows.keys() - old.keys(),
        "cancelled": old.keys() - rows.keys(),
        "changed": {k for k in rows.keys() & old.keys() if rows[k] != old[k]},
    }
    for key, ids in expected.items():
        values = current["changes"][key]
        check(type(values) is list and len(values) == len(ids)
              and {uid(v) for v in values} == ids, f"invalid {key} set")
    return {key: len(ids) for key, ids in expected.items()}


def load(path):
    return json.loads(path.read_bytes(), object_pairs_hook=unique_object, parse_constant=invalid_number)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("current", type=Path)
    parser.add_argument("previous", type=Path, nargs="?")
    args = parser.parse_args()
    try:
        print(json.dumps(validate_update(load(args.current), load(args.previous) if args.previous else None)))
    except (OSError, KeyError, TypeError, ValueError, OverflowError, ZoneInfoNotFoundError) as error:
        parser.error(str(error))
