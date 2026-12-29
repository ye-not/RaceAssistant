"""Read-only inventory of the shipped JSON. Run with Python 3.10+."""

import hashlib
import json
import re
import unicodedata
from collections import Counter, defaultdict
from datetime import date, datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

ROOT = Path(__file__).resolve().parents[2]
SEED = "RaceAssistantSeed.json"
CATALOG = "CircuitCatalog.json"
EXPECTED = Counter(
    files=29, circuits=115, series=32, stages=313, rec_4h=4,
    official_tests=17, test_sessions=30,
    schema_1=23, schema_4=2, schedules=25, events=1105,
    empty=2, missing_start=6, missing_zone=2, duration_conflict=10,
    same_start=119, same_start_rows=258, event_collision=1,
    stage_collision=1, outside_stage=36, needs_clarification=11, overnight=1, karting_mentions=51, withheld_lengths=21, unassigned=9, empty_type=2,
)


def check(condition, message):
    if not condition:
        raise ValueError(message)


def invalid_number(_):
    raise ValueError("nonfinite JSON value")


def unique_object(pairs):
    obj = {}
    for key, value in pairs:
        check(key not in obj, f"duplicate JSON member: {key}")
        obj[key] = value
    return obj


def field(obj, key, kind):
    check(isinstance(obj, dict) and type(obj.get(key)) is kind, f"invalid or missing {key}")
    value = obj[key]
    if kind is str:
        check(value.strip(), f"empty {key}")
    return value


def normalized(text):
    return unicodedata.normalize("NFC", text.strip().lower())


def name(obj, key="name"):
    return normalized(field(obj, key, str))


def names(entries):
    values = {name(item) for item in entries}
    check(len(values) == len(entries), "duplicate catalog name")
    return values


def clock(text):
    # Compare wall times in the source, without assuming the machine's time zone.
    fmt = "%H:%M:%S" if len(text) == 8 else "%H:%M"
    value = datetime.strptime(text, fmt)
    check(value.strftime(fmt) == text, "expected HH:mm or HH:mm:ss")
    return value


def analyze_events(schedule, stage):
    """Return counts and relative JSON pointers. Never discard concurrent events."""
    events = field(schedule, "events", list)
    stats = Counter(events=len(events))
    findings = []

    def note(code, pointer, detail=""):
        stats[code] += 1
        findings.append(f"{pointer} {code} {detail}".rstrip())

    zone = schedule.get("timeZoneIdentifier")
    if zone is None:
        note("missing_zone", "/timeZoneIdentifier")
    else:
        ZoneInfo(field(schedule, "timeZoneIdentifier", str))
    if not events:
        note("empty", "/events")

    groups = defaultdict(list)
    keys = defaultdict(list)
    for i, event in enumerate(events):
        pointer = f"/events/{i}"
        try:
            row = field(event, "sourceRow", int)
            title = name(event, "title")
            check(isinstance(event.get("type"), str), "invalid or missing type")
            if not event["type"].strip():
                note("empty_type", pointer + "/type", f"sourceRow={row}")
            for flag in ("isRace", "remind10Minutes", "remind5Minutes", "remind1Minute"):
                field(event, flag, bool)
            for field_name in ("classShortNames", "roleShortNames"):
                check(all(isinstance(x, str) for x in field(event, field_name, list)), field_name)

            day = date.fromisoformat(field(event, "date", str))
            minutes = field(event, "durationMinutes", int)
            check(minutes >= 0, "negative duration")
            if not stage["startDate"] <= day.isoformat() <= stage["endDate"]:
                note("outside_stage", pointer + "/date", day.isoformat())
            if event["startTime"] is None:
                note("missing_start", pointer + "/startTime", f"sourceRow={row}")
                continue
            start = clock(field(event, "startTime", str))
            groups[day, start].append(i)
            keys[day, start, title].append(i)
            if event.get("endTime") is None:
                if (start + timedelta(minutes=minutes)).date() != start.date():
                    note("overnight", pointer + "/durationMinutes")
                continue
            end = clock(field(event, "endTime", str))
            if end < start:
                note("overnight", pointer + "/endTime")
                end += timedelta(days=1)
            elapsed = (end - start) // timedelta(minutes=1)
            if elapsed != minutes:
                note("duration_conflict", pointer + "/durationMinutes",
                     f"sourceRow={row} declared={minutes} interval={elapsed}")
        except (ValueError, KeyError, OverflowError) as error:
            raise ValueError(f"{pointer} {error}") from error

    for indexes in groups.values():
        if len(indexes) > 1:
            note("same_start", "/events", f"indices={indexes}")
            stats["same_start_rows"] += len(indexes)
    for indexes in keys.values():
        if len(indexes) > 1:
            note("event_collision", "/events", f"indices={indexes}")
    return stats, findings


def matches_season(season, schedule):
    # SeedSeason.resolvedName and Season.init permit older year-only records.
    for data, key in ((season, "year"), (season, "declaredStartYear"), (schedule, "seasonYear")):
        if data.get(key) is not None:
            field(data, key, int)
    legacy = season.get("year")
    display = (season.get("name") or "").strip() or (str(legacy) if legacy is not None else "Сезон")
    year = season.get("declaredStartYear")
    if year is None:
        year = legacy
    if year is None:
        year = int(display[:4]) if display[:4].isdecimal() else 0
    return (normalized(display) == normalized(schedule.get("seasonName") or "")
            or year == schedule.get("seasonYear"))


def circuit_overlaps(seed, catalog):
    # Different full names can share a label. Report both rows without joining them.
    labels = defaultdict(dict)
    for path, rows in [(CATALOG + "#/circuits", catalog["circuits"]),
                       (SEED + "#/referenceData/circuits", seed["referenceData"]["circuits"])]:
        for index, row in enumerate(rows):
            full = name(row)
            for label in {full, name(row, "shortName")}:
                labels[label].setdefault(full, []).append(f"{path}/{index}")
    for label in sorted(labels):
        records = labels[label]
        if len(records) > 1:
            yield " ".join(sorted(pointer for paths in records.values() for pointer in paths))


KARTING = re.compile(r"\b(?:картинг\w*|картодром\w*|карт(?:ов)?|kart\w*|go[ -]?kart\w*)\b", re.I)


def karting_markers(item, path):
    if isinstance(item, str):
        if KARTING.search(item):
            yield path
    elif isinstance(item, list):
        for i, child in enumerate(item):
            yield from karting_markers(child, f"{path}/{i}")
    elif isinstance(item, dict):
        for key in sorted(item):
            segment = key.replace("~", "~0").replace("/", "~1")
            yield from karting_markers(item[key], f"{path}/{segment}")


def check_map(seed, catalog):
    circuits = names(seed["referenceData"]["circuits"])
    points = field(catalog, "mapPoints", list)
    base = [entry for entry in catalog["circuits"] if entry.get("latitude") is not None]
    check(len(base) == 9 and len(points) == 106, "map inventory")
    check(names(base + points) == circuits, "map coverage")
    places = {row["name"]: (row["city"], row["country"]) for row in seed["referenceData"]["circuits"]}
    for point in base + points:
        check(-90 <= point["latitude"] <= 90 and -180 <= point["longitude"] <= 180, "invalid coordinates")
    for point in points:
        check(places.get(point["name"]) == (point["city"], point["country"]), "map identity")
        check(point["source"].startswith("https://") and date.fromisoformat(point["checkedAt"]), "map source")


def inventory(documents):
    seed, catalog = documents[SEED], documents[CATALOG]
    check(seed["schemaVersion"] == 5 and catalog["version"] == 16, "seed or catalog version")
    check(seed["scheduleImports"] == [], "unexpected inline schedules")
    schedules = [stem + ".json" for stem in field(seed, "scheduleFiles", list)]
    check(len(set(schedules)) == len(schedules), "duplicate schedule reference")
    separate = {"RATS.json", "OfficialTests.json"}
    check(separate.isdisjoint(schedules), "separate resource in production schedules")
    check(set(documents) == {SEED, CATALOG, *schedules, *separate}, "missing or unreferenced resource")
    catalogued = names(field(catalog, "circuits", list))
    series = names(field(catalog, "series", list))
    circuits = names(seed["referenceData"]["circuits"])
    check(catalogued <= circuits, "unknown catalog circuit")
    for entry in catalog["circuits"]:
        check(type(entry["lengthMeters"]) in (int, float) and entry["lengthMeters"] > 0, "invalid length")
    check(series == names(seed["series"]), "series sets differ")
    stats = Counter(files=len(documents), circuits=len(circuits), series=len(series), withheld_lengths=len(circuits - catalogued),
                    circuit_label_overlap=0, karting_mentions=0)
    demo = names(documents["RATS.json"]["series"])
    check(demo == {normalized("Race Assistant Test Series (RATS) · Тест")} and demo.isdisjoint(series),
          "demo series must remain isolated")
    tests = documents["OfficialTests.json"]
    check(len({item["id"] for item in tests}) == len(tests), "duplicate test ID")
    for item in tests:
        check(name(item, "series") in series and name(item, "circuit") in circuits, "invalid test binding")
        check(item["source"].startswith("https://") and date.fromisoformat(item["checked"]), "missing source")
        start, end = date.fromisoformat(item["start"]), date.fromisoformat(item["end"])
        check(start <= end, "reversed test dates")
        try:
            zone = ZoneInfo(item["zone"])
        except ZoneInfoNotFoundError as error:
            raise ValueError("invalid test zone") from error
        stats["official_tests"] += 1
        for row in item["rows"]:
            check(start <= date.fromisoformat(row["day"]) <= end, "test session outside event")
            times = [datetime.fromisoformat(row["day"] + "T" + row[k]).replace(tzinfo=zone)
                     for k in ("from", "to")]
            check(times[0] < times[1], "reversed test session")
            stats["test_sessions"] += 1
    findings = []
    for pointers in circuit_overlaps(seed, catalog):
        stats["circuit_label_overlap"] += 1
        findings.append(f"circuit_label_overlap {pointers}")
    for filename in sorted(documents):
        for pointer in karting_markers(documents[filename], filename + "#"):
            stats["karting_mentions"] += 1
            findings.append(f"{pointer} karting_marker")

    for i, circuit in enumerate(catalog["circuits"]):
        if circuit.get("needsClarification"):
            stats["needs_clarification"] += 1
            findings.append(f"{CATALOG}#/circuits/{i} needs_clarification")

    stages = []
    seasons = defaultdict(list)
    for i, championship in enumerate(seed["series"]):
        for j, season in enumerate(field(championship, "seasons", list)):
            seasons[name(championship)].append((season, i, j))
            by_name = defaultdict(list)
            for k, stage in enumerate(field(season, "stages", list)):
                pointer = f"{SEED}#/series/{i}/seasons/{j}/stages/{k}"
                if stage.get("circuitName") == "":
                    stats["unassigned"] += 1
                    findings.append(f"{pointer} unassigned circuit")
                else:
                    check(name(stage, "circuitName") in circuits, f"{pointer} unknown circuit")
                check(date.fromisoformat(stage["startDate"]) <= date.fromisoformat(stage["endDate"]),
                      f"{pointer} inverted dates")
                by_name[name(stage)].append(k)
                stages.append(pointer)
                stats["stages"] += 1
                if name(championship) == "rec" and name(stage) == "4h":
                    stats["rec_4h"] += 1
                    findings.append(f"{pointer} REC 4h {stage['startDate']} {stage['circuitName']}")
            for indexes in by_name.values():
                if len(indexes) > 1:
                    stats["stage_collision"] += 1
                    findings.append(f"{SEED}#/series/{i}/seasons/{j}/stages stage_collision indices={indexes}")

    covered = set()
    for filename in schedules:
        doc = documents[filename]
        version = field(doc, "schemaVersion", int)
        stats[f"schema_{version}"] += 1
        for i, schedule in enumerate(field(doc, "scheduleImports", list)):
            path = f"{filename}#/scheduleImports/{i}"
            stats["schedules"] += 1
            # The importer accepts either season name or year. Flag ambiguous targets.
            candidates = [(season, si, sj) for season, si, sj in seasons[name(schedule, "seriesName")]
                          if matches_season(season, schedule)]
            check(len(candidates) == 1, f"{path} matched {len(candidates)} seasons")
            season, si, sj = candidates[0]
            matches = [(stage, f"{SEED}#/series/{si}/seasons/{sj}/stages/{k}")
                       for k, stage in enumerate(season["stages"])
                       if name(stage) == name(schedule, "stageName")]
            check(len(matches) == 1, f"{path} matched {len(matches)} stages")
            stage, target = matches[0]
            check(target not in covered, f"{path} duplicate target {target}")
            covered.add(target)
            try:
                counts, notes = analyze_events(schedule, stage)
            except (ValueError, KeyError, ZoneInfoNotFoundError) as error:
                raise ValueError(f"{path} {error}") from error
            stats.update(counts)
            findings.append(f"{target} <- {path} events={counts['events']}")
            findings.extend(path + note for note in notes)
    findings.extend(f"{pointer} no_file" for pointer in stages if pointer not in covered)
    return stats, findings


def validate(inputs, baseline):
    errors = []
    docs = {}
    for filename in sorted(inputs.keys() | baseline.keys()):
        if filename not in inputs:
            errors.append(f"{filename} missing")
            continue
        data = inputs[filename]
        if hashlib.sha256(data).hexdigest() != baseline.get(filename):
            errors.append(f"{filename} unexpected file or SHA-256")
        try:
            docs[filename] = json.loads(data, object_pairs_hook=unique_object, parse_constant=invalid_number)
        except ValueError as error:
            errors.append(f"{filename} {error}")
    if len(docs) != len(inputs):
        return {}, [], errors
    try:
        stats, findings = inventory(docs)
        check_map(docs[SEED], docs[CATALOG])
    except (ValueError, TypeError, KeyError, AttributeError) as error:
        return {}, [], errors + [str(error)]
    for key in sorted(EXPECTED.keys() | stats.keys()):
        if stats[key] != EXPECTED[key]:
            errors.append(f"{key} expected={EXPECTED[key]} actual={stats[key]}")
    return stats, findings, errors


def read_baseline():
    manifest = Path(__file__).with_name("baseline.sha256")
    baseline = {}
    for line in manifest.read_text(encoding="utf-8").splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  Race Assistant/([^/]+\.json)", line)
        check(match and match[2] not in baseline, "invalid baseline entry")
        baseline[match[2]] = match[1]
    return baseline


def main():
    baseline = read_baseline()
    inputs = {p.name: p.read_bytes() for p in (ROOT / "Race Assistant").glob("*.json")}
    return report(inputs, baseline)


def report(inputs, baseline):
    stats, findings, errors = validate(inputs, baseline)
    print(json.dumps(dict(stats), sort_keys=True))
    for line in findings:
        print(line)
    for error in errors:
        print("ERROR", error)
    print("FAIL" if errors else "PASS with known findings")
    return int(bool(errors))


if __name__ == "__main__":
    raise SystemExit(main())
