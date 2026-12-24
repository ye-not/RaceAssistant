from datetime import time
from secrets import token_urlsafe

from django.contrib.admin.models import LogEntry
from django.contrib.auth.models import Group, Permission, User
from django.test import Client, TestCase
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

    def form(self, **changes):
        data = {
            "series": "Картинг", "stage": "Этап один", "day": "2027-01-14",
            "zone": "Europe/Rome", "rows-TOTAL_FORMS": "1", "rows-INITIAL_FORMS": "0",
            "rows-0-title": "Практика", "rows-0-start": "10:00",
            "rows-0-end": "10:30", "rows-0-minutes": "30",
        }
        data.update(changes)
        return data

    def create(self, **changes):
        response = self.client.post(self.add, self.form(**changes), follow=True)
        self.assertContains(response, "Проверка пройдена")
        return Draft.objects.get(series=changes.get("series", "Картинг"))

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
        data = self.form(stage="Этап два", **{"rows-INITIAL_FORMS": "1", "rows-0-id": draft.rows.get().pk})
        self.assertEqual(self.client.post(change, data).status_code, 302)
        data.update({"stage": "Ошибка", "rows-0-minutes": "90"})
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
