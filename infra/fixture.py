"""Run only inside drill.sh's disposable clusters."""
import json
import os
from pathlib import Path

from django.contrib.auth.models import Permission
from django.db import transaction
from django.test import Client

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
        case.save_version()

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
snapshot = json.dumps([
    user.pk, sorted(user.get_all_permissions()), draft.pk, first.pk, second.pk,
    list(draft.versions.order_by("number").values()), api, client.get("/v1/schedules").json(),
], sort_keys=True, default=str)
if expected.exists():
    assert expected.read_text() == snapshot
    print("MATCH: user, permissions, editor, versions, identifiers, schedules, delta")
else:
    expected.write_text(snapshot)
