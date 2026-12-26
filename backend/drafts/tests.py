from datetime import time
from secrets import token_urlsafe

from django.contrib.admin.models import LogEntry
from django.contrib.auth.models import Group, Permission, User
from django.test import Client, TestCase, TransactionTestCase
from django.urls import reverse

from .models import Draft, Session


class DraftTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        group = Group.objects.create(name="Редакторы")
        group.permissions.set(Permission.objects.filter(
            content_type__app_label="drafts",
            codename__in=["add_draft", "change_draft", "add_session", "change_session"],
        ))
        cls.editor = User.objects.create_user("editor", is_staff=True)
        cls.editor.groups.add(group)
        cls.add = reverse("admin:drafts_draft_add")
        cls.index = reverse("admin:drafts_draft_changelist")

    def setUp(self):
        self.client.force_login(self.editor)

    @staticmethod
    def form(**changes):
        data = {
            "series": "Картинг", "stage": "Этап один", "day": "2027-01-14",
            "zone": "Europe/Rome", "rows-TOTAL_FORMS": "1", "rows-INITIAL_FORMS": "0",
            "rows-0-title": "Практика", "rows-0-start": "10:00",
            "rows-0-end": "10:30", "rows-0-minutes": "30",
        }
        for i in range(int(changes.get("rows-TOTAL_FORMS", 1))):
            data[f"rows-{i}-is_public"] = "True"
            data[f"rows-{i}-kind"] = "other"
        data.update(changes)
        return data

    def create(self, **changes):
        response = self.client.post(self.add, self.form(**changes), follow=True)
        self.assertContains(response, "Проверка пройдена")
        return Draft.objects.get(series=changes.get("series", "Картинг"))

    def test_sports_preview_publication_withdrawal_and_rollback(self):
        admin = User.objects.create_user("publisher", is_staff=True, is_superuser=True)
        self.client.force_login(admin)
        fields = {"rows-TOTAL_FORMS": 2, "rows-0-kind": "race", "rows-0-roles": "SC, LC",
                  "rows-0-classes": "GT4", "rows-0-venue": "Pit", "rows-1-title": "Closed",
                  "rows-1-start": "12:00", "rows-1-end": "12:30", "rows-1-minutes": 30,
                  "rows-1-is_public": "False"}
        draft = self.create(**fields)

        def preview(n):
            return self.client.get(reverse("admin:draft_version", args=[draft.pk, n]))

        def publish(n):
            return self.client.post(reverse("admin:draft_publish", args=[draft.pk, n]), {"expected": n})

        self.assertContains(preview(1), "Добавлены (1)")
        self.assertFalse(hasattr(draft, "publication"))
        self.assertEqual(publish(1).status_code, 302)
        draft.refresh_from_db()
        url = reverse("schedule_update", args=[draft.publication.pk])
        first = self.client.get(url).json()
        self.assertNotContains(Client().get("/v1/schedules"), "Closed")
        self.assertEqual(len(first["rows"]), 1)
        row = first["rows"][0]
        self.assertEqual(row["roles"], ["LC", "SC"])
        self.assertEqual(row["classes"], ["GT4"])
        self.assertEqual((row["kind"], row["venue"], row["isPublic"]), ("race", "Pit", True))
        ids = [r.pk for r in draft.rows.all()]
        fields.update({"rows-INITIAL_FORMS": 2, "rows-0-id": ids[0], "rows-1-id": ids[1],
                       "rows-0-venue": "Grid", "rows-1-title": "New", "rows-1-is_public": "True"})
        change = reverse("admin:drafts_draft_change", args=[draft.pk])
        self.assertEqual(self.client.post(change, self.form(expected=1, **fields)).status_code, 302)
        page = preview(2)
        for label in ["Добавлены (1)", "Изменены (1)", "Pit", "Grid"]:
            self.assertContains(page, label)
        self.assertEqual(self.client.get(url).json(), first)
        self.assertEqual(publish(2).status_code, 302)
        second = self.client.get(url, {"since": first["versionId"]}).json()
        self.assertEqual(second["changes"]["changed"], [row["id"]])
        fields["rows-0-is_public"] = "False"
        self.assertEqual(self.client.post(change, self.form(expected=2, **fields)).status_code, 302)
        self.assertContains(preview(3), "Отменены (1)")
        self.assertEqual(publish(3).status_code, 302)
        third = self.client.get(url, {"since": second["versionId"]}).json()
        self.assertEqual(third["changes"]["cancelled"], [row["id"]])
        self.assertEqual([r["title"] for r in third["rows"]], ["New"])
        self.assertNotContains(Client().get("/v1/schedules"), "Практика")
        fields["rows-1-is_public"] = "False"
        self.assertEqual(self.client.post(change, self.form(expected=3, **fields)).status_code, 302)
        self.assertEqual(publish(4).status_code, 422)
        self.assertEqual(self.client.get(url).json()["versionId"], third["versionId"])
        rollback = reverse("admin:draft_release", args=[draft.pk, 1])
        self.assertEqual(self.client.post(rollback, {"expected": 4, "current": third["versionId"],
                                                     "confirm": "publish"}).status_code, 302)
        self.assertEqual(self.client.get(url).json()["rows"], first["rows"])
        self.assertEqual(draft.rows.get(is_public=False).title, "Closed")

    def test_bad_audience_not_saved(self):
        for fields in ({"rows-0-roles": "SC, SC"}, {"rows-0-classes": "GT4,"},
                       {"rows-0-classes": "x" * 65}, {"rows-0-is_public": ""}):
            self.assertContains(self.client.post(self.add, self.form(**fields)), "errorlist")
            self.assertFalse(Draft.objects.exists())

    def test_closed_access_and_csrf(self):
        self.client.logout()
        self.assertRedirects(self.client.get(self.add), reverse("admin:login") + "?next=" + self.add)
        registration = "/editor/register/"
        before = User.objects.count()
        self.assertRedirects(self.client.post(registration, {"username": "visitor"}),
                             reverse("admin:login") + "?next=" + registration)
        self.assertEqual(User.objects.count(), before)
        self.client.force_login(self.editor)
        self.assertEqual(self.client.get(registration).status_code, 404)
        staff = User.objects.create_user("unassigned", is_staff=True)
        self.client.force_login(staff)
        self.assertEqual(self.client.post(self.add, self.form()).status_code, 403)
        strict = Client(enforce_csrf_checks=True)
        strict.force_login(self.editor)
        self.assertEqual(strict.post(self.add, self.form()).status_code, 403)
        self.assertFalse(Draft.objects.exists())

    def test_two_series_and_rendering(self):
        page = self.client.get(self.add)
        self.assertContains(page, "Проверка черновика")
        self.assertContains(page, 'for="id_series"')
        self.assertContains(page, "Финиш завтра")
        self.assertNotContains(page, "Опубликовать")
        first = self.create(**{"rows-0-title": "<b>Заезд</b>"})
        second = self.create(series="Кубок")
        self.assertEqual(second.rows.get().title, "Практика")
        page = self.client.get(reverse("admin:drafts_draft_change", args=[first.pk]))
        self.assertContains(page, "&lt;b&gt;Заезд&lt;/b&gt;")
        self.assertNotContains(page, "<b>Заезд</b>")
        self.assertNotContains(page, "Практика")
        self.assertEqual(self.client.get("/v1/catalog").json()["items"], [])
        # Admin routes unknown object paths through the legacy change URL.
        attempt = self.client.post(f"{self.index}{first.pk}/publish/", follow=True)
        self.assertEqual(attempt.redirect_chain[-1], (reverse("admin:index"), 302))
        self.assertEqual(LogEntry.objects.count(), 2)
        self.assertEqual(Draft.objects.count(), 2)
        self.assertEqual(self.client.get("/v1/catalog").json()["items"], [])

    def test_empty_and_malformed(self):
        for changes in ({"rows-TOTAL_FORMS": "0"}, {"zone": ""}, {"zone": "Mars/Test"},
                        {"rows-0-start": "25:61"}, {"rows-0-minutes": "0"}, {"stage": ""}):
            with self.subTest(changes=changes):
                response = self.client.post(self.add, self.form(**changes))
                self.assertContains(response, "errorlist")
                self.assertFalse(Draft.objects.exists())

    def test_second_row_diagnostics_and_atomic_save(self):
        data = self.form(**{"rows-TOTAL_FORMS": "2", "rows-1-title": "Финал",
                           "rows-1-start": "11:00", "rows-1-end": "11:50", "rows-1-minutes": "45"})
        response = self.client.post(self.add, data)
        self.assertContains(response, "Длительность не совпадает")
        forms = response.context["inline_admin_formsets"][0].formset.forms
        self.assertFalse(forms[0].errors)
        self.assertIn("minutes", forms[1].errors)
        self.assertFalse(Session.objects.exists())
        data["rows-1-minutes"] = "50"
        self.assertEqual(self.client.post(self.add, data).status_code, 302)
        self.assertEqual(Draft.objects.get().rows.count(), 2)

    def test_midnight_is_explicit(self):
        data = {"rows-0-start": "23:30", "rows-0-end": "01:00", "rows-0-minutes": "90"}
        self.assertContains(self.client.post(self.add, self.form(**data)), "Окончание должно быть позже")
        draft = self.create(**data, **{"rows-0-next_day": "on"})
        self.assertTrue(draft.rows.get().next_day)
        self.assertEqual(draft.rows.get().end, time(1))

    def test_clock_change(self):
        for day in ("2027-03-28", "2027-10-31"):
            data = self.form(day=day, **{"rows-0-start": "02:30"})
            self.assertContains(self.client.post(self.add, data), "отсутствует или неоднозначно")
        self.create(day="2027-03-28", **{"rows-0-start": "01:45", "rows-0-end": "03:15"})

    def test_edit_log_and_rejected_change(self):
        draft = self.create()
        change = reverse("admin:drafts_draft_change", args=[draft.pk])
        data = self.form(stage="Этап два", expected=1, **{"rows-INITIAL_FORMS": "1", "rows-0-id": draft.rows.get().pk})
        self.assertEqual(self.client.post(change, data).status_code, 302)
        data.update({"expected": 2, "stage": "Ошибка", "rows-0-minutes": "90"})
        self.assertContains(self.client.post(change, data), "Длительность не совпадает")
        draft.refresh_from_db()
        self.assertEqual(draft.stage, "Этап два")
        self.assertEqual(draft.rows.get().minutes, 30)
        self.assertEqual(LogEntry.objects.filter(user=self.editor, object_id=str(draft.pk)).count(), 2)

    def test_author_is_server_assigned_and_scoped(self):
        another = User.objects.create_user("other", is_staff=True)
        another.groups.add(Group.objects.get())
        draft = self.create(author=another.pk)
        self.assertEqual(draft.author, self.editor)
        self.client.force_login(another)
        self.assertNotContains(self.client.get(self.index), draft.stage)
        change = reverse("admin:drafts_draft_change", args=[draft.pk])
        self.assertRedirects(self.client.post(change, self.form(stage="Другой")), reverse("admin:index"))
        draft.refresh_from_db()
        self.assertEqual(draft.stage, "Этап один")
        self.client.force_login(User.objects.create_user("admin", is_staff=True, is_superuser=True))
        self.assertContains(self.client.get(change), draft.stage)

    def test_staff_login_and_submit_with_csrf(self):
        client = Client(enforce_csrf_checks=True)
        secret = token_urlsafe(24)
        self.editor.set_password(secret)
        self.editor.save()
        login = reverse("admin:login")
        self.assertEqual(client.get(login).status_code, 200)
        result = client.post(login, {
            "username": self.editor.username, "password": secret,
            "csrfmiddlewaretoken": client.cookies["csrftoken"].value,
            "next": self.add,
        }, follow=True)
        self.assertContains(result, "Проверка черновика")
        response = client.post(self.add, self.form(
            csrfmiddlewaretoken=client.cookies["csrftoken"].value), follow=True)
        self.assertContains(response, "Проверка пройдена")
        self.assertEqual(Draft.objects.get().author, self.editor)

    def test_versions_and_admin_restore(self):
        draft = self.create(**{"rows-0-title": "<b>Заезд</b>"})
        first = draft.versions.get()
        self.assertEqual((first.number, first.editor, first.created), (1, self.editor, draft.updated))
        change = reverse("admin:drafts_draft_change", args=[draft.pk])
        history = reverse("admin:draft_versions", args=[draft.pk])
        detail = reverse("admin:draft_version", args=[draft.pk, 1])
        page = self.client.get(change)
        self.assertContains(page, history)
        self.assertContains(page, 'name="expected" value="1"')
        data = self.form(stage="Новый", expected=1, **{
            "rows-INITIAL_FORMS": "1", "rows-0-id": draft.rows.get().pk,
            "rows-TOTAL_FORMS": "2", "rows-1-title": "Ночь", "rows-1-start": "23:55",
            "rows-1-end": "00:05", "rows-1-next_day": "on", "rows-1-minutes": "10",
        })
        self.assertEqual(self.client.post(change, data).status_code, 302)
        self.assertContains(self.client.post(change, data), "уже изменён")
        second = draft.versions.get(number=2)
        self.assertTrue(second.snapshot["rows"][1]["next_day"])
        self.assertContains(self.client.get(history), detail)
        self.assertContains(self.client.get(detail), "&lt;b&gt;Заезд&lt;/b&gt;")
        self.assertEqual(self.client.post(detail, {"expected": 2}).status_code, 403)
        other = User.objects.create_user("other", is_staff=True)
        other.groups.add(Group.objects.get())
        self.client.force_login(other)
        self.assertEqual(self.client.get(detail).status_code, 404)
        admin = User.objects.create_user("admin", is_staff=True, is_superuser=True)
        strict = Client(enforce_csrf_checks=True)
        strict.force_login(admin)
        self.assertEqual(strict.post(detail, {"expected": 2}).status_code, 403)
        self.client.force_login(admin)
        self.assertContains(self.client.get(detail), "Восстановить № 1")
        self.assertRedirects(self.client.post(detail, {"expected": 2}), history)
        self.assertEqual(self.client.post(detail, {"expected": 2}).status_code, 409)
        draft.refresh_from_db()
        self.assertEqual((draft.revision, draft.author, draft.stage), (3, self.editor, "Этап один"))
        self.assertEqual(draft.rows.get().title, "<b>Заезд</b>")
        third = draft.versions.get(number=3)
        self.assertEqual((third.editor, third.restored_from), (admin, 1))
        self.assertEqual(list(draft.versions.values_list("snapshot", flat=True)),
                         [first.snapshot, second.snapshot, first.snapshot])
        self.assertEqual(self.client.get("/v1/catalog").json()["items"], [])

    def test_history_failure_rolls_back_rows_and_parent(self):
        from unittest.mock import patch

        draft = self.create()
        change = reverse("admin:drafts_draft_change", args=[draft.pk])
        data = self.form(stage="Изменён", expected=1, **{
            "rows-INITIAL_FORMS": "1", "rows-0-id": draft.rows.get().pk, "rows-0-title": "Ночь"})
        with patch("drafts.admin.record", side_effect=RuntimeError), self.assertRaises(RuntimeError):
            self.client.post(change, data)
        draft.refresh_from_db()
        self.assertEqual((draft.stage, draft.rows.get().title, draft.revision), ("Этап один", "Практика", 1))
        self.assertEqual(self.client.post(change, data).status_code, 302)
        self.client.force_login(User.objects.create_user("admin", is_staff=True, is_superuser=True))
        detail = reverse("admin:draft_version", args=[draft.pk, 1])
        with patch("drafts.history.record", side_effect=RuntimeError), self.assertRaises(RuntimeError):
            self.client.post(detail, {"expected": 2})
        draft.refresh_from_db()
        self.assertEqual((draft.stage, draft.rows.get().title, draft.revision), ("Изменён", "Ночь", 2))
        self.assertEqual(draft.versions.count(), 2)


    def test_incomplete_edit_does_not_skip_validation(self):
        draft = self.create()
        change = reverse("admin:drafts_draft_change", args=[draft.pk])
        response = self.client.post(change, self.form(expected=1, day="2027-03-28"))
        self.assertContains(response, "Неполный набор")
        draft.refresh_from_db()
        self.assertEqual((draft.revision, draft.rows.count()), (1, 1))

    def test_broken_history_is_never_restored(self):
        draft = self.create()
        version = draft.versions.get()
        source = version.snapshot
        detail = reverse("admin:draft_version", args=[draft.pk, 1])
        self.client.force_login(User.objects.create_user("admin", is_staff=True, is_superuser=True))
        for rows in ([], [{}], [dict(source["rows"][0], minutes=42)], [dict(source["rows"][0], start="invalid")]):
            version.snapshot = dict(source, stage="Broken", rows=rows)
            version.save()
            self.assertEqual(self.client.post(detail, {"expected": 1}).status_code, 422)
            draft.refresh_from_db()
            self.assertEqual((draft.stage, draft.rows.get().minutes, draft.versions.count()), ("Этап один", 30, 1))


    def test_explicit_publication_is_stable_and_separate_from_restore(self):
        draft = self.create()
        api = reverse("schedules")
        publish = reverse("admin:draft_publish", args=[draft.pk, 1])
        self.assertEqual(Client().get(api).json()["items"], [])
        self.assertEqual(self.client.post(publish, {"expected": 1}).status_code, 403)
        admin = User.objects.create_user("publisher", is_staff=True, is_superuser=True)
        self.client.force_login(admin)
        strict = Client(enforce_csrf_checks=True)
        strict.force_login(admin)
        self.assertEqual(strict.post(publish, {"expected": 1}).status_code, 403)
        self.assertEqual(self.client.get(publish).status_code, 405)
        self.assertEqual(self.client.post(publish, {"expected": 0}).status_code, 409)
        self.assertEqual(Client().get(api).json()["items"], [])
        for _ in range(2):
            self.assertEqual(self.client.post(publish, {"expected": 1}).status_code, 302)
        self.assertEqual(LogEntry.objects.filter(user=admin).count(), 1)
        first = Client().get(api).json()["items"][0]
        self.assertEqual(set(first), {"id", "series", "stage", "day", "zone", "version", "rows"})
        self.assertEqual(first["version"], 1)
        data = self.form(stage="Новый", expected=1, **{"rows-INITIAL_FORMS": 1, "rows-0-id": draft.rows.get().pk})
        change = reverse("admin:drafts_draft_change", args=[draft.pk])
        self.assertEqual(self.client.post(change, data).status_code, 302)
        self.assertEqual(self.client.post(publish, {"expected": 1}).status_code, 409)
        self.assertEqual(Client().get(api).json()["items"], [first])
        second = reverse("admin:draft_publish", args=[draft.pk, 2])
        self.assertEqual(self.client.post(second, {"expected": 2}).status_code, 302)
        restore = reverse("admin:draft_version", args=[draft.pk, 1])
        self.assertEqual(self.client.post(restore, {"expected": 2}).status_code, 302)
        self.assertEqual(Client().get(api).json()["items"], [dict(first, stage="Новый", version=2)])
        self.assertEqual(Client().post(api).status_code, 405)

    def test_invalid_publication_keeps_catalog_empty(self):
        draft = self.create()
        draft.versions.update(snapshot={})
        self.client.force_login(User.objects.create_user("publisher", is_staff=True, is_superuser=True))
        publish = reverse("admin:draft_publish", args=[draft.pk, 1])
        self.assertEqual(self.client.post(publish, {"expected": 1}).status_code, 422)
        self.assertEqual(Client().get(reverse("schedules")).json()["items"], [])


class ParallelEditTests(TransactionTestCase):
    def test_only_one_editor_can_commit_the_same_revision(self):
        from concurrent.futures import ThreadPoolExecutor
        from threading import Barrier
        from django.db import connections

        user = User.objects.create_user("operator", is_superuser=True, is_staff=True)
        clients = [Client(), Client()]
        for client in clients:
            client.force_login(user)
        data = DraftTests.form()
        self.assertEqual(clients[0].post(reverse("admin:drafts_draft_add"), data).status_code, 302)
        draft = Draft.objects.get()
        data.update({"expected": 1, "rows-INITIAL_FORMS": 1, "rows-0-id": draft.rows.get().pk})
        change = reverse("admin:drafts_draft_change", args=[draft.pk])
        barrier = Barrier(2)

        def submit(index):
            try:
                barrier.wait(timeout=30)
                response = clients[index].post(change, dict(data, stage=f"Этап {index}"))
                if response.status_code == 200:
                    self.assertContains(response, "уже изменён")
                return response.status_code
            finally:
                connections.close_all()

        with ThreadPoolExecutor(max_workers=2) as pool:
            codes = list(pool.map(submit, [0, 1]))
        self.assertCountEqual(codes, [200, 302])
        draft.refresh_from_db()
        self.assertEqual(draft.stage, f"Этап {codes.index(302)}")
        self.assertEqual(draft.versions.count(), 2)
        self.assertEqual(draft.versions.get(number=2).snapshot["stage"], draft.stage)
