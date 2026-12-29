from datetime import timedelta

from django.contrib.auth.models import Permission, User
from django.core.exceptions import PermissionDenied, ValidationError
from django.test import TestCase
from django.utils import timezone

from .content import save_content
from unittest.mock import patch
from .models import OfficialLink, Announcement


class ContentTests(TestCase):
    def setUp(self):
        self.editor = User.objects.create(username="editor", is_staff=True)
        self.editor.user_permissions.set(Permission.objects.filter(
            content_type__app_label="catalog", codename__regex="^(add|change)_"))
        self.publisher = User.objects.create(username="publisher", is_staff=True, is_superuser=True)
        self.target = "stage:synthetic"
        for module in ("admin", "content"):
            mock = patch(f"catalog.{module}.targets", return_value={self.target: "Synthetic"})
            mock.start()
            self.addCleanup(mock.stop)
        self.now = timezone.now()
        self.msg = Announcement(category="schedule", title="Программа", summary="Старт", body="Время уточнено",
                                starts=self.now - timedelta(hours=1), ends=self.now + timedelta(hours=1),
                                action="history", roles="official, SC", subscriptions="Series")

    def get(self, path="updates"):
        return self.client.get("/v1/" + path).json()["messages" if path == "updates" else path]

    def test_links_admin_cycle(self):
        self.client.force_login(self.publisher)
        path = "/editor/catalog/officiallink/"
        data = dict(target=self.target, timing="https://example.org/live", stream="", expected=0, operation="draft")
        self.assertEqual(self.client.post(path+"add/", data).status_code, 302)
        link = OfficialLink.objects.get()
        edit = f"{path}{link.pk}/change/"
        self.assertEqual(self.get("links"), [])
        self.assertContains(self.client.get(edit), "https://example.org/live")
        for rev, action, result in [(1, "publish", data["timing"]), (2, "draft", data["timing"]),
                                    (3, "publish", "https://example.org/new"), (4, "withdraw", None)]:
            if rev == 2:
                data["timing"] = "https://example.org/new"
            self.assertEqual(self.client.post(edit, dict(data, operation=action, expected=rev)).status_code, 302)
            self.assertEqual(self.get("links"), [dict(id=self.target, revision=[2,2,4,5][rev-1],
                                                       timing=result, stream=None)])
        self.assertEqual(len(OfficialLink.objects.get().history), 5)

    def test_permissions(self):
        self.client.force_login(self.editor)
        for obj in [self.msg, OfficialLink(target=self.target)]:
            save_content(obj, self.editor, "draft", 0)
            for op in ("withdraw", "publish"):
                with self.assertRaises(PermissionDenied):
                    save_content(obj, self.editor, op, 1)
        self.assertEqual(self.get(), [])
        self.assertEqual(self.get("links"), [])
        path = f"/editor/catalog/officiallink/{OfficialLink.objects.get().pk}/change/"
        self.assertEqual(self.client.post(path, {"operation": "publish", "expected": 1, "timing": "https://example.org/live"}).status_code, 200)
        self.assertEqual(self.get("links"), [])
        self.client.logout()
        self.assertEqual(self.client.get("/editor/catalog/announcement/").status_code, 302)

    def test_revisions_and_audience(self):
        m = self.msg
        save_content(m, self.editor, "draft", 0)
        self.assertEqual(self.get(), [])
        save_content(m, self.publisher, "publish", 1)
        first = self.get()[0]
        self.assertEqual(first["audience"], {"roles": ["official","SC"], "subscriptions": ["Series"]})
        self.assertFalse({"history","editor","pk","draft","author","published"} & first.keys())
        m.title = "Новая программа"
        save_content(m, self.editor, "draft", 2)
        self.assertEqual(self.get()[0], first)
        with self.assertRaises(ValidationError):
            save_content(m, self.publisher, "publish", 2)
        save_content(m, self.publisher, "publish", 3)
        self.assertEqual(self.get()[0]["revision"], 4)
        self.assertEqual(self.get()[0]["id"], first["id"])
        self.assertEqual(self.get()[0]["title"], m.title)
        save_content(m, self.publisher, "withdraw", 4)
        self.assertEqual(self.get(), [])

    def test_times_and_multiple(self):
        self.msg.starts = self.now + timedelta(minutes=5)
        save_content(self.msg, self.publisher, "publish", 0)
        self.assertEqual(self.get(), [])
        for i in range(2):
            save_content(Announcement(category="app", title=str(i), summary="A", body="B",
                        starts=self.now-timedelta(days=1), ends=self.now+timedelta(days=1)), self.publisher,"publish",0)
        self.assertEqual(len(self.get()), 2)
        self.msg.ends = self.now
        with self.assertRaises(ValidationError):
            self.msg.full_clean()

    def test_invalid_urls(self):
        for address in ("http://example.org","https://login@example.org","file:///fixture", "https://example.org:90000", "javascript:alert(1)"):
            with self.assertRaises(ValidationError):
                OfficialLink(target=self.target, stream=address).full_clean()
            self.msg.action = "external"
            self.msg.value = address
            with self.assertRaises(ValidationError):
                self.msg.full_clean()

    def test_expired_history(self):
        self.msg.starts = self.now - timedelta(days=35)
        self.msg.ends = self.now - timedelta(days=31)
        save_content(self.msg, self.publisher, "publish", 0)
        self.assertEqual(self.get(), [])
        self.msg.ends = self.now - timedelta(hours=1)
        save_content(self.msg, self.publisher, "publish", 1)
        self.assertEqual(len(self.get()), 1)

    def test_announcement_admin_preview(self):
        self.client.force_login(self.publisher)
        path = "/editor/catalog/announcement/"
        start, end = [timezone.localtime(t) for t in (self.msg.starts, self.msg.ends)]
        data = dict(title="<script>demo</script>", category="app", summary="Demo", body="Draft",
                    starts_0=start.date(), starts_1=start.strftime("%H:%M:%S"),
                    ends_0=end.date(), ends_1=end.strftime("%H:%M:%S"),
                    priority=1, expected=0, operation="draft")
        self.assertEqual(self.client.post(path+"add/", data).status_code, 302)
        edit = f"{path}{Announcement.objects.get().pk}/change/"
        preview = self.client.get(edit)
        self.assertNotContains(preview, "<script>demo</script>")
        self.assertContains(preview, "&lt;script&gt;demo&lt;/script&gt;")
        self.assertEqual(self.get(), [])
        self.assertEqual(self.client.post(edit, dict(data, operation="publish")).status_code, 200)
        self.assertEqual(self.get(), [])
        self.assertEqual(self.client.post(edit, dict(data, expected=1, operation="publish")).status_code, 302)
        self.assertEqual(self.get()[0]["revision"], 2)
