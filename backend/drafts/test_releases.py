from datetime import date, time
from unittest.mock import patch

from django.contrib.admin.models import LogEntry
from django.contrib.auth.models import Permission, User
from django.test import Client, TestCase
from django.urls import reverse

from .history import record
from .models import Draft, Release, Session
from .publication import publish_locked


class ReleaseAdminTests(TestCase):
    def setUp(self):
        self.editor = User.objects.create_user("editor", is_staff=True)
        self.editor.user_permissions.set(Permission.objects.filter(content_type__app_label="drafts"))
        self.admin = User.objects.create_user("publisher", is_staff=True, is_superuser=True)
        self.client.force_login(self.admin)
        self.draft = Draft.objects.create(series="Series", stage="Stage", day=date(2027, 4, 1),
                                          zone="UTC", author=self.editor)
        self.row = self.add_row("Original")
        removed = self.add_row("Removed")
        record(self.draft, self.editor)
        self.old = publish_locked(self.draft, self.draft.versions.get(), self.admin)
        removed.delete()
        self.row.title = "Renamed"
        self.row.save()
        self.add_row("Added")
        self.draft.revision = 2
        self.draft.save()
        record(self.draft, self.editor)
        self.new = publish_locked(self.draft, self.draft.versions.get(number=2), self.admin)
        self.listing = reverse("admin:draft_releases", args=[self.draft.pk])
        self.detail = reverse("admin:draft_release", args=[self.draft.pk, 1])
        self.api = reverse("schedule_update", args=[self.old.publication_id])
        self.confirm = {"expected": 2, "current": self.new.pk, "confirm": "publish"}

    def add_row(self, title):
        return Session.objects.create(draft=self.draft, title=title, start=time(9), end=time(10), minutes=60)

    def test_preview_diff_rollback_and_replay(self):
        page = self.client.get(reverse("admin:draft_versions", args=[self.draft.pk]))
        self.assertContains(page, self.listing)
        self.assertContains(self.client.get(self.detail), "Original")
        page = self.client.get(self.listing, {"base": 1})
        for item in ["publisher", "Добавлены (1)", "Изменены (1)", "Отменены (1)", "Original",
                     "Renamed", "Added", "Removed", str(self.row.uid)]:
            self.assertContains(page, item)
        self.assertEqual(self.client.get(self.listing, {"base": 99}).status_code, 404)
        self.assertEqual(self.client.get(self.listing, {"base": "invalid"}).status_code, 400)
        self.assertEqual(self.client.post(self.detail, dict(self.confirm, confirm="")).status_code, 400)
        self.assertEqual(self.client.post(self.detail, dict(self.confirm, current=self.old.pk)).status_code, 409)
        self.assertEqual(self.client.post(self.detail, self.confirm).status_code, 302)
        self.assertEqual(self.client.post(self.detail, self.confirm).status_code, 409)
        latest = Release.objects.get(number=3)
        self.assertEqual(latest.revision.restored_from, 1)
        self.assertEqual(latest.publisher, self.admin)
        self.assertEqual(Release.objects.count(), 3)
        data = Client().get(self.api, {"since": self.old.pk}).json()
        self.assertEqual(data["versionId"], str(latest.pk))
        self.assertEqual(data["rows"], self.old.payload["rows"])
        self.assertFalse(any(data["changes"].values()))
        self.assertEqual(self.draft.rows.get(uid=self.row.uid).title, "Original")
        self.assertEqual(LogEntry.objects.filter(user=self.admin).count(), 1)

    def test_permission_and_csrf(self):
        self.client.force_login(self.editor)
        self.assertEqual(self.client.get(self.listing).status_code, 403)
        self.assertEqual(self.client.post(self.detail, self.confirm).status_code, 403)
        strict = Client(enforce_csrf_checks=True)
        strict.force_login(self.admin)
        self.assertEqual(strict.post(self.detail, self.confirm).status_code, 403)
        self.assertEqual(Release.objects.count(), 2)

    def test_rollback_fails_after_editor_changes(self):
        self.draft.revision += 1
        self.draft.stage = "Pending"
        self.draft.save()
        record(self.draft, self.editor)
        self.assertEqual(self.client.post(self.detail, self.confirm).status_code, 409)
        self.assertEqual(Release.objects.count(), 2)
        self.assertEqual(Client().get(self.api).json()["stage"], "Stage")

    def test_atomic_on_audit_failure(self):
        with patch("drafts.admin.DraftAdmin.log_change", side_effect=RuntimeError), self.assertRaises(RuntimeError):
            self.client.post(self.detail, self.confirm)
        self.draft.refresh_from_db()
        self.assertEqual(self.draft.revision, 2)
        self.assertEqual(self.draft.rows.get(uid=self.row.uid).title, "Renamed")
        self.assertEqual(self.draft.versions.count(), 2)
        self.assertEqual(Release.objects.count(), 2)
        self.assertEqual(Client().get(self.api).json()["versionId"], str(self.new.pk))
