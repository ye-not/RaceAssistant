"""Permutations below change in-memory copies, never the pinned resources."""

import csv
import json
import unittest
from itertools import permutations

from validate import CATALOG, EXPECTED, ROOT, SEED, check_map, inventory


class IdentityTests(unittest.TestCase):
    def setUp(self):
        self.documents = {
            p.name: json.loads(p.read_bytes())
            for p in (ROOT / "Race Assistant").glob("*.json")
        }
        self.seed = self.documents[SEED]
        self.catalog = self.documents[CATALOG]
        self.rec = next(s for s in self.seed["series"] if s["name"] == "REC")
        self.season = self.rec["seasons"][0]
        self.qatar = self.documents["Schedule_F1_Qatar_2026.json"]["scheduleImports"][0]

    def test_r2_delivery_keys_and_shared_weekends(self):
        with (ROOT / "docs/data/content-001-r2.tsv").open(encoding="utf-8") as file:
            rows = list(csv.DictReader(file, delimiter="\t"))
        expected = {(series["name"], season["name"], stage["name"], stage["startDate"])
                    for series in self.seed["series"] for season in series["seasons"]
                    if season["declaredEndYear"] == 2027 for stage in season["stages"]}
        self.assertEqual(len(rows), 255)
        self.assertEqual(len({r["id"] for r in rows}), 255)
        self.assertEqual({(r["series"], r["season"], r["stage"], r["start"]) for r in rows}, expected)
        sessions = [key for r in rows if r["sessions"] != "-" for key in r["sessions"].split(",")]
        self.assertEqual(len(sessions), 40)
        self.assertEqual(len(set(sessions)), 40)
        self.assertEqual(sorted(r["start"] for r in rows if r["weekend"] == "gp27-Монреаль"),
                         ["2027-05-20", "2027-05-20", "2027-05-21"])
        self.assertEqual(sorted(len(r["sessions"].split(",")) for r in rows if r["weekend"] == "jerez27"), [6, 8])

    def test_rec_named_target_stays_ambiguous_in_all_24_orders(self):
        stages = self.season["stages"]
        four = [s for s in stages if s["name"] == "4h"]
        self.assertCountEqual(
            [(s["startDate"], s["circuitName"]) for s in four],
            [("2026-05-30", "Moscow Raceway"), ("2026-06-27", "Moscow Raceway"),
             ("2026-07-10", "Igora Drive"), ("2026-08-01", "Moscow Raceway")],
        )
        others = [s for s in stages if s["name"] != "4h"]
        self.qatar.update(seriesName=" REC ", stageName=" 4H ")
        for order in permutations(four):
            self.season["stages"] = [*order, *others]
            with self.assertRaisesRegex(ValueError, "matched 4 stages"):
                inventory(self.documents)

    def test_a_unique_target_is_scoped_to_its_season_and_series(self):
        # The same stage name in a different series or year is not a collision.
        shadow = dict(self.season["stages"][0], name=self.qatar["stageName"])
        self.season["stages"].append(shadow)
        f1 = next(s for s in self.seed["series"] if s["name"] == "Formula 1")
        f1["seasons"].append({"name": "2025", "declaredStartYear": 2025, "stages": [shadow]})
        for _ in range(2):
            f1["seasons"].reverse()
            self.seed["series"].reverse()
            stats, _ = inventory(self.documents)
            self.assertEqual(stats["schedules"], 25)
            self.assertEqual(stats["outside_stage"], 36)

    def test_legacy_year_is_resolved_without_a_name(self):
        self.season.pop("name")
        self.season["year"] = self.season.pop("declaredStartYear")
        self.qatar.update(seriesName="REC", stageName="500 Вёрст")
        self.qatar.pop("seasonName")
        stats, _ = inventory(self.documents)
        self.assertEqual(stats["schedules"], 25)

    def test_conflicting_name_and_year_reject_both_orders(self):
        self.rec["seasons"].append({"name": "Earlier", "declaredStartYear": 2025, "stages": []})
        self.qatar.update(seriesName="REC", stageName="500 Вёрст", seasonYear=2025)
        for _ in range(2):
            self.rec["seasons"].reverse()
            with self.assertRaisesRegex(ValueError, "matched 2 seasons"):
                inventory(self.documents)

    def test_two_files_for_one_stage_are_rejected_either_way(self):
        other = self.documents["Schedule_F1_Mexico_2026.json"]["scheduleImports"][0]
        self.qatar.update(stageName=other["stageName"])
        for _ in range(2):
            self.seed["scheduleFiles"].reverse()
            with self.assertRaisesRegex(ValueError, "duplicate target"):
                inventory(self.documents)

    def test_no_match_does_not_choose_an_arbitrary_stage(self):
        self.qatar["stageName"] = "Unlisted"
        with self.assertRaisesRegex(ValueError, "matched 0 stages"):
            inventory(self.documents)

    def test_catalog_duplicates_after_case_space_and_unicode_normalization(self):
        self.catalog["circuits"].extend([{"name": " École "}, {"name": "e\u0301cole"}])
        with self.assertRaisesRegex(ValueError, "duplicate catalog name"):
            inventory(self.documents)

    def test_duplicate_series_cannot_widen_schedule_search(self):
        self.seed["series"].append(dict(self.rec, name=" rec "))
        with self.assertRaisesRegex(ValueError, "duplicate catalog name"):
            inventory(self.documents)

    def test_missing_season_is_not_a_wildcard(self):
        self.qatar.pop("seasonName")
        self.qatar.pop("seasonYear")
        with self.assertRaisesRegex(ValueError, "matched 0 seasons"):
            inventory(self.documents)

    def test_short_name_overlap_is_reported_without_merging(self):
        circuits = self.catalog["circuits"]
        self.seed["referenceData"]["circuits"].append({"name": "NRing", "shortName": "Z"})
        circuits.append({"name": "NRing", "shortName": "Z", "lengthMeters": 1234})
        for _ in range(2):
            circuits.reverse()
            stats, _ = inventory(self.documents)
            self.assertEqual(stats["circuit_label_overlap"], 1)
            self.assertEqual(stats["circuits"], 116)

    def test_reversing_arrays_preserves_all_schedule_assignments(self):
        def assignments():
            stats, findings = inventory(self.documents)
            self.assertEqual(stats, EXPECTED)
            result = {}
            for line in findings:
                if " <- " in line:
                    pointer, source = line.split(" <- ")
                    target = self.seed
                    for part in pointer.split("#/")[1].split("/"):
                        target = target[int(part)] if isinstance(target, list) else target[part]
                    result[source] = (target["name"], target["startDate"], target["circuitName"])
            self.assertEqual(len(result), 25)
            return result

        before = assignments()
        self.seed["scheduleFiles"].reverse()
        self.seed["series"].reverse()
        self.catalog["circuits"].reverse()
        self.seed["referenceData"]["circuits"].reverse()
        for series in self.seed["series"]:
            for season in series["seasons"]:
                season["stages"].reverse()
        for stem in self.seed["scheduleFiles"]:
            self.documents[stem + ".json"]["scheduleImports"][0]["events"].reverse()
        self.assertEqual(assignments(), before)

    def test_map_requires_complete_locations_and_sources(self):
        check_map(self.seed, self.catalog)
        points = self.catalog["mapPoints"]
        for field, invalid in (("latitude", 91), ("longitude", -181), ("city", "wrong"),
                               ("source", ""), ("checkedAt", "invalid"), ("name", points[1]["name"])):
            with self.subTest(field=field):
                changed = [dict(points[0], **{field: invalid}), *points[1:]]
                with self.assertRaises(ValueError):
                    check_map(self.seed, dict(self.catalog, mapPoints=changed))

    def test_karting_markers_are_evidence_not_a_track_classification(self):
        stats, initial = inventory(self.documents)
        self.assertEqual(stats["karting_mentions"], 51)
        # Five new matches are references to existing venues in the map index.
        self.assertEqual(sum("#/mapPoints/" in note and "karting_marker" in note for note in initial), 5)
        self.rec["discipline"] = "Картинг"
        self.catalog["circuits"][0].update(description="Kartodromo", notes="Go-kart")
        self.qatar["events"][0]["title"] = "Karting"
        stats, notes = inventory(self.documents)
        self.assertEqual(stats["karting_mentions"], 55)
        self.assertIn(f"{CATALOG}#/circuits/0/notes karting_marker", notes)
