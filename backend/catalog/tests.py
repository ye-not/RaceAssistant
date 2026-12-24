import json
from pathlib import Path
from uuid import UUID

from django.test import TestCase

from .models import Circuit


SPEC = json.loads((Path(__file__).parent.parent / "openapi.json").read_text())
LIST = "/v1/catalog"
DETAIL = LIST + "/{id}"
PUBLIC_ID = UUID("11111111-1111-4111-8111-111111111111")


def success_example(path, name=None):
    response = SPEC["paths"][path]["get"]["responses"]["200"]["content"]["application/json"]
    return response["examples"][name]["value"] if name else response["example"]


def error_example(name):
    return SPEC["components"]["responses"][name]["content"]["application/json"]["example"]


class CatalogTests(TestCase):
    def test_empty_list(self):
        response = self.client.get(LIST)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), success_example(LIST, "empty"))

    def test_list_and_detail_match_public_examples(self):
        Circuit.objects.create(name="Hidden")
        Circuit.objects.create(id=PUBLIC_ID, name="Test Circuit A", is_public=True)
        for url, example in [
            (LIST, success_example(LIST, "public")),
            (DETAIL.format(id=PUBLIC_ID), success_example(DETAIL)),
        ]:
            with self.subTest(url=url):
                response = self.client.get(url)
                self.assertEqual(response.status_code, 200)
                self.assertEqual(response.json(), example)
                head = self.client.head(url)
                self.assertEqual(head.status_code, 200)
                self.assertEqual(head.content, b"")

    def test_list_order_is_stable(self):
        second = Circuit.objects.create(id=UUID(int=2), name="A", is_public=True)
        first = Circuit.objects.create(id=UUID(int=1), name="B", is_public=True)
        rows = self.client.get(LIST).json()["items"]
        self.assertEqual([row["id"] for row in rows], [str(first.id), str(second.id)])

    def test_private_is_indistinguishable_from_missing(self):
        private = Circuit.objects.create(name="Hidden")
        self.assertFalse(private.is_public)
        self.assertEqual(self.client.get(LIST).json(), success_example(LIST, "empty"))
        for circuit_id in (private.id, PUBLIC_ID):
            with self.subTest(circuit_id=circuit_id):
                url = DETAIL.format(id=circuit_id)
                response = self.client.get(url)
                self.assertEqual(response.status_code, 404)
                self.assertEqual(response.json(), error_example("NotFound"))
                self.assertEqual(self.client.head(url).status_code, 404)

    def test_unsupported_version_rejected_before_lookup(self):
        for url in ("/v2/catalog", f"/v2/catalog/{PUBLIC_ID}", "/v01/catalog"):
            with self.subTest(url=url), self.assertNumQueries(0):
                response = self.client.get(url)
                self.assertEqual(response.status_code, 400)
                self.assertEqual(response.json(), error_example("UnsupportedVersion"))

    def test_write_methods_do_not_access_data(self):
        public = Circuit.objects.create(name="A", is_public=True)
        private = Circuit.objects.create(name="Hidden")
        for url in (LIST, DETAIL.format(id=public.id), DETAIL.format(id=private.id)):
            for method in ("POST", "PUT", "PATCH", "DELETE"):
                with self.subTest(url=url, method=method), self.assertNumQueries(0):
                    response = self.client.generic(
                        method, url, b'{"name":"Changed"}', content_type="application/json"
                    )
                    self.assertEqual(response.status_code, 405)
                    self.assertEqual(response["Allow"], "GET, HEAD")
                    self.assertEqual(response.json(), error_example("MethodNotAllowed"))
