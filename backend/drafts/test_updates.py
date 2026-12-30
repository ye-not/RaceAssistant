import json
from datetime import date, time
from pathlib import Path
from unittest.mock import patch
from uuid import UUID, uuid4

from django.contrib.auth.models import User
from django.core.exceptions import ValidationError
from django.test import TestCase
from django.urls import reverse

from .history import record
from .models import Draft, Release, Session
from .publication import changes, publish_locked


class UpdateTests(TestCase):
    def setUp(self):
        self.editor = User.objects.create_user("test-editor")
        self.draft = Draft.objects.create(series="Series", stage="Round", zone="UTC",
                                          day=date(2027, 1, 3), author=self.editor)
        self.row = self.add_row()
        self.release = self.save_version()
        self.url = reverse("schedule_update", args=[self.release.publication_id])

    def add_row(self):
        return Session.objects.create(draft=self.draft, title="Race", start=time(8), end=time(8, 15), minutes=15)

    def save_version(self, publish=True):
        self.draft.revision = self.draft.versions.count() + 1
        self.draft.save()
        record(self.draft, self.editor)
        if publish:
            return publish_locked(self.draft, self.draft.versions.get(number=self.draft.revision), self.editor)

    def test_portable_contract_and_replay(self):
        response = self.client.get(self.url)
        item = json.loads(response.content)
        spec = json.loads((Path(__file__).parents[1] / "openapi.json").read_text())
        self.assertIn("/v2/schedules/{id}", spec["paths"])
        self.assertEqual(set(item), set(spec["components"]["schemas"]["ScheduleUpdate"]["required"]))
        self.assertEqual(UUID(item["id"]), self.release.publication_id)
        self.assertEqual(UUID(item["versionId"]), self.release.pk)
        self.assertEqual(item["schemaVersion"], 2)
        self.assertEqual(item["rows"], [{"title": "Race", "start": "08:00:00", "end": "08:15:00",
                                         "minutes": 15, "next_day": False, "id": str(self.row.uid),
                                         "roles": [], "classes": [], "kind": "other", "venue": "", "isPublic": True}])
        self.assertEqual(item["changes"]["added"], [str(self.row.uid)])
        replay = self.client.get(self.url, {"since": item["versionId"].upper()}).json()
        self.assertFalse(replay["changed"])
        self.assertEqual(replay["rows"], item["rows"])
        self.assertEqual(replay["changes"], {"added": [], "changed": [], "cancelled": []})
        self.assertEqual(self.client.head(self.url).content, b"")
        self.assertEqual(self.client.post(self.url).status_code, 405)

    def test_known_version_spans_renames_moves_cancellations_and_equal_names(self):
        other = self.add_row()
        base = self.save_version()
        self.assertEqual(len(base.payload["rows"]), 2)
        self.row.start, self.row.end = time(9), time(9, 15)
        self.row.save()
        moved = self.save_version()
        diff = changes(base.payload, moved.payload)
        self.assertEqual(diff, {"added": [], "changed": [str(self.row.uid)], "cancelled": []})
        other.delete()
        self.row.title = "Renamed"
        self.row.save()
        new = self.add_row()
        latest = self.save_version()
        self.draft.stage = "Not published"
        self.save_version(publish=False)
        item = self.client.get(self.url, {"since": str(base.pk)}).json()
        self.assertTrue(item["changed"])
        self.assertEqual(item["versionId"], str(latest.pk))
        self.assertEqual(item["stage"], "Round")
        self.assertEqual(item["rows"], latest.payload["rows"])
        self.assertEqual(item["changes"], {"changed": [str(self.row.uid)], "cancelled": [str(other.uid)],
                                           "added": [str(new.uid)]})

    def test_no_false_session_changes(self):
        same = self.save_version()
        self.assertNotEqual(same.pk, self.release.pk)
        self.assertFalse(any(changes(self.release.payload, same.payload).values()))
        self.draft.day = date(2027, 1, 4)
        later = self.save_version()
        self.assertEqual(changes(same.payload, later.payload)["changed"], [str(self.row.uid)])

    def test_invalid_or_unrelated_versions(self):
        self.assertEqual(self.client.get(self.url, {"since": "unknown"}).status_code, 400)
        self.assertEqual(self.client.get(self.url, {"since": str(uuid4())}).status_code, 409)
        self.assertEqual(self.client.get(reverse("schedule_update", args=[uuid4()])).status_code, 404)

    def test_log_write_failure_preserves_both_apis(self):
        api = reverse("schedules")
        original = [self.client.get(url).json() for url in (self.url, api)]
        self.draft.stage = "Changed"
        self.save_version(publish=False)
        with patch.object(Release.objects, "create", side_effect=RuntimeError), self.assertRaises(RuntimeError):
            publish_locked(self.draft, self.draft.versions.get(number=2), self.editor)
        self.assertEqual([self.client.get(url).json() for url in (self.url, api)], original)
        self.assertEqual(Release.objects.count(), 1)

    def test_legacy_defaults_and_audience_comparisons(self):
        current = self.release.payload
        legacy = dict(current, rows=[{k: v for k, v in current["rows"][0].items()
                                     if k not in self.row.attributes()}])
        self.assertFalse(any(changes(legacy, current).values()))
        for key, value in [("roles", ["SC"]), ("classes", ["GT4"]), ("venue", "Pit"), ("kind", "race")]:
            after = dict(current, rows=[dict(current["rows"][0], **{key: value})])
            self.assertEqual(changes(current, after)["changed"], [str(self.row.uid)])

    def test_partial_or_ambiguous_snapshot_is_not_published(self):
        for values in ({"roles": ["A,B"]}, {"isPublic": None}):
            version = self.draft.versions.get()
            version.snapshot["rows"][0].update(values)
            with self.assertRaises(ValidationError):
                publish_locked(self.draft, version, self.editor)
        version = self.draft.versions.get()
        del version.snapshot["rows"][0]["isPublic"]
        with self.assertRaises(ValidationError):
            publish_locked(self.draft, version, self.editor)

    def test_discovery_lifecycle_and_privacy(self):
        from django.core.management import call_command
        from django.core.management.base import CommandError
        from catalog.content import targets

        index = reverse("schedule_index")
        first = self.client.get(index)
        self.assertEqual(self.client.get(index, HTTP_IF_NONE_MATCH=first["ETag"]).status_code, 304)
        self.assertEqual(self.client.post(index).status_code, 405)
        item = first.json()["items"][0]
        self.assertEqual(set(item), {"id", "versionId", "version", "state", "identity"})
        self.assertIsNone(item["identity"])
        self.draft.stage = "Not yet public"
        self.save_version(False)
        self.assertEqual(self.client.get(index).content, first.content)
        self.assertNotContains(self.client.get(self.url), "Not yet public")
        stage = uuid4()
        keys = {k: UUID(next(x.split(":")[1] for x in targets() if x.startswith(k + ":")))
                for k in ("series", "circuit")}
        def update(**kw):
            call_command("schedule_identity", str(self.release.publication_id), **kw)
        with self.assertRaises(CommandError):
            update(stage=UUID("0059950c-f6bc-4157-8ecd-86f44ceeaccc"), season="2027", **keys)
        update(stage=stage, season="2027", **keys)
        with self.assertRaises(CommandError):
            update(stage=uuid4(), season="2027", **keys)
        linked = self.client.get(index, HTTP_IF_NONE_MATCH=first["ETag"])
        self.assertEqual(linked.json()["items"][0]["identity"]["stageID"], f"stage:{stage}")
        self.draft.day = date(2027, 1, 4)
        release = self.save_version()
        latest = self.client.get(index, HTTP_IF_NONE_MATCH=linked["ETag"]).json()["items"][0]
        self.assertEqual(latest["versionId"], str(release.pk))
        self.assertEqual(latest["identity"], linked.json()["items"][0]["identity"])
        for state in ("cancelled", "withdrawn"):
            update(state=state)
            self.assertEqual(self.client.get(index).json()["items"][0]["state"], state)
            self.assertEqual(self.client.get(self.url).status_code, 410)
            self.assertEqual(self.client.get("/v1/schedules").json()["items"], [])
        update(state="active")
        self.assertEqual(self.client.get(self.url).status_code, 200)
