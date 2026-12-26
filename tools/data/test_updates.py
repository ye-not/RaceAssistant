import copy
import unittest
from uuid import UUID

from check_update import validate_update


def key(n):
    return str(UUID(int=n))


def session(n, start="10:00:00", end="10:10:00", minutes=10, night=False):
    return dict(id=key(n), title="Heat", start=start, end=end, minutes=minutes, next_day=night)


def sample(*rows):
    return dict(schemaVersion=2, id=key(100), versionId=key(101), version=1,
                changed=True, series="Synthetic", stage="Round", zone="Europe/Rome",
                day="2027-03-27", rows=list(rows),
                changes=dict(added=[row["id"] for row in rows], changed=[], cancelled=[]))


class UpdateTests(unittest.TestCase):
    def test_karting_parallel_heats_and_replay(self):
        old = sample(session(1), session(2))
        self.assertEqual(validate_update(old)["added"], 2)
        replay = dict(old, rows=old["rows"][::-1], changed=False,
                      changes=dict(added=[], changed=[], cancelled=[]))
        self.assertEqual(sum(validate_update(replay, old).values()), 0)

    def test_sport_changes_and_legacy_defaults(self):
        old = sample(session(1))
        row = dict(session(1), roles=[], classes=[], kind="other", venue="", isPublic=True)
        same = dict(sample(row), changed=False, changes=dict(added=[], changed=[], cancelled=[]))
        self.assertEqual(validate_update(same, old)["changed"], 0)
        for edit in (dict(roles=["SC"]), dict(classes=["K"]), dict(kind="race"), dict(venue="Pit")):
            new = dict(sample(dict(row, **edit)), version=2, versionId=key(102),
                       changes=dict(added=[], changed=[key(1)], cancelled=[]))
            self.assertEqual(validate_update(new, old)["changed"], 1)
            with self.assertRaises(ValueError):
                validate_update(dict(same, rows=new["rows"]), old)

    def test_reject_private_or_invalid_audience(self):
        for edit in (dict(isPublic=False), dict(isPublic=1), dict(classes=["K", "K"]),
                     dict(roles="SC"), dict(kind=" "), dict(venue=None)):
            with self.assertRaises(ValueError):
                validate_update(sample(dict(session(1), **edit)))

    def test_endurance_midnight_and_dst(self):
        row = session(1, "23:00:00", "04:00:00", 240, True)
        self.assertEqual(validate_update(sample(row))["added"], 1)
        with self.assertRaises(ValueError):
            validate_update(sample(dict(row, minutes=300)))

    def test_missing_and_repeated_local_clock(self):
        for day in ("2027-03-28", "2027-10-31"):
            with self.assertRaises(ValueError):
                validate_update(dict(sample(session(1, "02:00:00", "02:10:00")), day=day))

    def test_sprint_skipped_versions_and_retime(self):
        old = sample(session(1), session(2))
        original = copy.deepcopy(old)
        new = dict(sample(session(3), session(1, "11:00:00", "11:10:00")),
                   versionId=key(105), version=5,
                   changes=dict(added=[key(3)], changed=[key(1)], cancelled=[key(2)]))
        self.assertEqual(validate_update(new, old), dict(added=1, changed=1, cancelled=1))
        new["changes"]["changed"] = []
        with self.assertRaises(ValueError):
            validate_update(new, old)
        self.assertEqual(old, original)

    def test_id_conflicts_and_invalid_payloads(self):
        old = sample(session(1))
        for bad in (sample(session(1), session(1)), sample(session(0)),
                    sample(dict(session(1), minutes=True)), dict(old, id=key(99)),
                    dict(old, versionId=key(102)), dict(old, series="Changed", changed=False,
                    changes=dict(added=[], cancelled=[], changed=[]))):
            with self.assertRaises(ValueError):
                validate_update(bad, old)
