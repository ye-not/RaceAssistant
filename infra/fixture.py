"""Run only inside drill.sh's disposable clusters."""
import json
import os
from datetime import timedelta
from pathlib import Path
from uuid import UUID, uuid4

from django.contrib.auth.models import Permission
from django.core.management import call_command
from django.db import transaction
from django.utils import timezone
from django.test import Client

from catalog.content import save_content, targets
from catalog.models import Announcement, OfficialLink
from drafts.models import Draft, Release
from drafts.test_updates import UpdateTests

expected = Path(os.environ["EXPECTED"])
if not expected.exists():
    with transaction.atomic():
        case = UpdateTests()
        case.setUp()
        case.editor.is_staff = True
        case.editor.set_password(os.environ["DRILL_PASSWORD"])
        case.editor.save()
        case.editor.user_permissions.add(Permission.objects.get(codename="view_draft"))
        case.row.title = "Updated"
        case.row.save()
        latest = case.save_version()
        ids = targets()
        keys = {kind: UUID(next(key.split(":")[1] for key in ids if key.startswith(kind + ":")))
                for kind in ("series", "circuit")}
        call_command("schedule_identity", str(latest.publication_id), stage=uuid4(), season="2027", **keys)
        grants = Permission.objects.filter(content_type__app_label="catalog", codename__in=[
            "add_announcement", "change_announcement", "publish_announcement",
            "add_officiallink", "change_officiallink", "publish_officiallink",
        ])
        case.editor.user_permissions.add(*grants)
        link = OfficialLink(target="circuit:" + str(keys["circuit"]), timing="https://example.org/live")
        now = timezone.now()
        news = Announcement(category="info", title="Synthetic", summary="Demo", body="Test",
                            starts=now - timedelta(hours=1), ends=now + timedelta(days=1))
        for obj in (link, news):
            save_content(obj, case.editor, "publish", 0)

draft = Draft.objects.get()
user = draft.author
client = Client()
assert client.login(username=user.username, password=os.environ["DRILL_PASSWORD"])
assert user.has_perm("drafts.view_draft") and not user.has_perm("drafts.delete_draft")
assert client.get("/editor/drafts/draft/").status_code == 200
assert Client().get("/editor/").status_code == 302
first, second = Release.objects.order_by("number")
api = client.get(f"/v2/schedules/{second.publication_id}", {"since": first.pk}).json()
assert api["rows"][0]["title"] == "Updated"
assert api["changes"]["changed"]
index = client.get("/v2/schedules")
assert index.status_code == 200 and index.json()["items"][0]["identity"]
assert client.get("/v2/schedules", HTTP_IF_NONE_MATCH=index["ETag"]).status_code == 304
links = client.get("/v1/links").json()
updates = client.get("/v1/updates").json()
assert links["count"] == 1 and links["links"][0]["timing"] == "https://example.org/live"
assert updates["messages"][0]["title"] == "Synthetic"
snapshot = json.dumps([
    index.json(), links, updates, OfficialLink.objects.get().history, Announcement.objects.get().history,
    user.pk, sorted(user.get_all_permissions()), draft.pk, first.pk, second.pk,
    list(draft.versions.order_by("number").values()), api, client.get("/v1/schedules").json(),
], sort_keys=True, default=str)
if expected.exists():
    assert expected.read_text() == snapshot
    print("MATCH: user, permissions, editor, versions, identifiers, schedules, delta, identity, links, updates")
else:
    expected.write_text(snapshot)
