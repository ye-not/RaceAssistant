import io
import json
from contextlib import redirect_stdout
import unittest

from validate import EXPECTED, ROOT, SEED, analyze_events, read_baseline, report, validate


def event(**changes):
    return {
        "title": "Session", "type": "schedule", "isRace": False,
        "sourceRow": 1, "date": "2026-07-10", "startTime": "13:45",
        "endTime": "14:00", "durationMinutes": 15,
        "remind10Minutes": False, "remind5Minutes": False, "remind1Minute": False,
        "roleShortNames": [], "classShortNames": [], **changes,
    }


def analyze(*events):
    schedule = {"events": list(events), "timeZoneIdentifier": "UTC"}
    stage = {"startDate": "2026-07-10", "endDate": "2026-07-11"}
    return analyze_events(schedule, stage)


class ScheduleTests(unittest.TestCase):
    def test_missing_field_has_pointer(self):
        item = event()
        del item["durationMinutes"]
        with self.assertRaisesRegex(ValueError, "/events/0 .*durationMinutes"):
            analyze(item)

    def test_null_start_has_no_invented_time(self):
        stats, notes = analyze(event(startTime=None))
        self.assertEqual(stats["missing_start"], 1)
        self.assertIn("/events/0/startTime", notes[0])

    def test_duplicate_key_differs_from_simultaneous_start(self):
        stats, notes = analyze(event(), event(title="Other"), event(title=" SESSION "))
        self.assertEqual(stats["same_start"], 1)
        self.assertEqual(stats["same_start_rows"], 3)
        self.assertEqual(stats["event_collision"], 1)
        self.assertIn("indices=[0, 2]", notes[-1])

    def test_seconds_are_significant(self):
        stats, _ = analyze(event(), event(startTime="13:45:01"))
        self.assertEqual(stats["event_collision"], 0)
        self.assertEqual(stats["same_start"], 0)

    def test_overnight_is_reported_without_false_conflict(self):
        stats, _ = analyze(event(startTime="23:30", endTime="01:00", durationMinutes=90))
        self.assertEqual(stats["overnight"], 1)
        self.assertEqual(stats["duration_conflict"], 0)

    def test_overnight_from_duration_only(self):
        stats, _ = analyze(event(startTime="23:30", endTime=None, durationMinutes=30))
        self.assertEqual(stats["overnight"], 1)


class BundleTests(unittest.TestCase):
    def setUp(self):
        self.data = {p.name: p.read_bytes() for p in (ROOT / "Race Assistant").glob("*.json")}
        self.baseline = read_baseline()

    def test_inventory_matches_audit_and_is_deterministic(self):
        result = validate(self.data, self.baseline)
        stats, notes, errors = result
        self.assertEqual(errors, [])
        self.assertEqual(stats, EXPECTED)
        self.assertEqual(sum("no_file" in note for note in notes), 288)
        self.assertEqual(result, validate(dict(reversed(self.data.items())), self.baseline))

    def test_demo_cannot_enter_production_schedule_list(self):
        seed = json.loads(self.data[SEED])
        seed["scheduleFiles"].append("RATS")
        self.data[SEED] = json.dumps(seed).encode()
        self.assertIn("separate resource in production schedules", validate(self.data, self.baseline)[2])

    def test_official_programme_validation(self):
        filename = "OfficialTests.json"
        original = self.data[filename]
        for field, value, reason in [
            ("circuit", "No such circuit", "invalid test binding"),
            ("zone", "Nowhere/Unknown", "invalid test zone"),
            ("source", "", "missing source"),
        ]:
            with self.subTest(field=field):
                events = json.loads(original)
                events[0][field] = value
                self.data[filename] = json.dumps(events).encode()
                self.assertIn(reason, validate(self.data, self.baseline)[2])

    def test_invalid_json_and_duplicate_members(self):
        for raw in (b"{", b'{"a":1,"a":2}', b'{"a":NaN}'):
            with self.subTest(raw=raw):
                self.data[SEED] = raw
                _, _, errors = validate(self.data, self.baseline)
                self.assertGreaterEqual(len(errors), 2)  # Digest and decoder.

    def test_bytes_change_even_with_identical_counts(self):
        self.data[SEED] += b"\n"
        stats, _, errors = validate(self.data, self.baseline)
        self.assertEqual(stats, EXPECTED)
        self.assertEqual(errors, [f"{SEED} unexpected file or SHA-256"])

    def test_missing_resource(self):
        missing = "Schedule_Sprint5.json"
        del self.data[missing]
        _, _, errors = validate(self.data, self.baseline)
        self.assertIn(f"{missing} missing", errors)

    def test_new_anomaly_does_not_pass_as_known(self):
        filename = "Schedule_F1_Qatar_2026.json"
        doc = json.loads(self.data[filename])
        doc["scheduleImports"][0]["events"][0] = event(durationMinutes=14)
        self.data[filename] = json.dumps(doc).encode()
        _, notes, errors = validate(self.data, self.baseline)
        self.assertIn("duration_conflict expected=10 actual=11", errors)
        self.assertTrue(any(f"{filename}#/scheduleImports/0/events/0/durationMinutes" in n
                            for n in notes))

    def test_conflicting_season_fields_are_not_resolved_by_order(self):
        seed = json.loads(self.data[SEED])
        seed["series"][0]["seasons"].append({
            "name": "Other", "declaredStartYear": 2026, "stages": []
        })
        self.data[SEED] = json.dumps(seed).encode()
        _, _, errors = validate(self.data, self.baseline)
        self.assertTrue(any("matched 2 seasons" in error for error in errors))

    def test_exit_code_rejects_an_extra_resource(self):
        with redirect_stdout(io.StringIO()):
            self.assertEqual(report(self.data, self.baseline), 0)
            self.data["extra.json"] = b"{}"
            self.assertEqual(report(self.data, self.baseline), 1)
