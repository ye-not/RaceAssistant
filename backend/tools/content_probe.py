"""Opt-in loopback probe. Run with manage.py test tools.content_probe on disposable PostgreSQL."""

from datetime import timedelta
from wsgiref.simple_server import make_server

from django.contrib.auth.models import User
from django.core.wsgi import get_wsgi_application
from django.test import TransactionTestCase
from django.utils import timezone

from catalog.models import Announcement, OfficialLink


class SimulatorProbe(TransactionTestCase):
    def test_mobile(self):
        self.client.force_login(User.objects.create(username="demo", is_staff=True, is_superuser=True))
        now = timezone.localtime()
        end = now + timedelta(hours=2)
        start = now - timedelta(hours=1)

        def edit(expected, operation):
            link = dict(target="stage:test-bahrain", timing=f"https://example.org/{min(3, expected+1)}", stream="")
            msg = dict(title="Тесты в Бахрейне", category="schedule", summary="Обновление программы",
                       body="Пример для проверки редакций", action="history", priority=3, hide="on",
                       starts_0=start.date(), starts_1=start.strftime("%H:%M:%S"),
                       ends_0=end.date(), ends_1=end.strftime("%H:%M:%S"))
            for model, data in [(OfficialLink, link), (Announcement, msg)]:
                path = "/editor/catalog/" + model._meta.model_name + "/"
                url = path + (f"{model.objects.get().pk}/change/" if expected else "add/")
                response = self.client.post(url, dict(data, operation=operation, expected=expected))
                self.assertEqual(response.status_code, 302, response.context["adminform"].form.errors if response.context else "")
                self.assertEqual(self.client.get(path + f"{model.objects.get().pk}/change/").status_code, 200)

        edit(0, "draft")
        edit(1, "publish")
        app = get_wsgi_application()
        requests = []

        def readonly(environ, start_response):
            if environ["REQUEST_METHOD"] != "GET" or environ["PATH_INFO"] not in ("/v1/links", "/v1/updates"):
                start_response("404 Not Found", [])
                return []
            requests.append(environ["PATH_INFO"])
            return app(environ, start_response)

        with make_server("127.0.0.1", 55718, readonly) as http:
            http.timeout = 300
            print("Ready for ContentTests.localEditor", flush=True)
            for op in ("publish", "withdraw", None):
                for path in ("/v1/links", "/v1/updates"):
                    http.handle_request()
                    self.assertEqual(requests, [path])
                    requests.clear()
                if op:
                    edit(OfficialLink.objects.get().revision, op)
