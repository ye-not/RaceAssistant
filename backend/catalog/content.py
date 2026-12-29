import json
import plistlib
from datetime import datetime, timedelta
from functools import lru_cache
from pathlib import Path

from django.conf import settings
from django.core.exceptions import PermissionDenied, ValidationError
from django.db import connection, transaction
from django.http import HttpResponse
from django.utils import timezone
from django.utils.translation import gettext as _
from django.views.decorators.http import require_GET

from .models import OfficialLink, Announcement


@lru_cache
def targets():
    path = Path(settings.RA_CONTENT_INDEX)
    if not path.is_file():
        return {}
    with path.open("rb") as file:
        return {r["id"]: r["label"] for r in plistlib.load(file)}


def wire(data):
    return json.dumps(data, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()


def published(model):
    return list(model.objects.filter(published__isnull=False).order_by("pk").values_list("published", flat=True))


def message_feed(rows):
    return {"schemaVersion": 1, "messages": rows}


@require_GET
def updates(request):
    now = timezone.now()
    rows = [r for r in published(Announcement)
            if datetime.fromisoformat(r["publishAt"]) <= now < datetime.fromisoformat(r["expiresAt"]) + timedelta(days=30)]
    return response(message_feed(rows))


@require_GET
def links(request):
    rows = published(OfficialLink)
    return response(dict(schemaVersion=1, complete=True, count=len(rows), links=rows))


def response(feed):
    return HttpResponse(wire(feed), content_type="application/json", headers={"Cache-Control": "no-store"})


def allowed(user, model, action):
    label = model._meta.model_name
    return (user.is_active and user.is_staff and user.has_perm("catalog.change_" + label)
            and (action == "draft" or user.has_perm("catalog.publish_" + label)))


@transaction.atomic
def save_content(obj, user, action, expected):
    model = type(obj)
    if action not in ("draft", "publish", "withdraw") or not allowed(user, model, action):
        raise PermissionDenied
    if not obj.pk and not user.has_perm("catalog.add_" + model._meta.model_name):
        raise PermissionDenied
    # Serialize publication against the total client budget, including concurrent creates.
    with connection.cursor() as cursor:
        cursor.execute("SELECT pg_advisory_xact_lock(%s)", [170017])
    prior = model.objects.select_for_update().get(pk=obj.pk) if obj.pk else None
    if expected != (prior.revision if prior else 0):
        raise ValidationError(_("Редакция изменилась. Перезагрузите страницу."))
    if model is OfficialLink:
        if obj.target not in targets() or (prior and obj.target != prior.target):
            raise ValidationError(_("Неизвестный объект или изменение привязки."))
    elif prior:
        obj.uid = prior.uid
    obj.full_clean()
    obj.history = prior.history if prior else []
    obj.published = prior.published if prior else None
    obj.revision = expected + 1
    snapshot = obj.snapshot()
    if action == "publish":
        obj.published = snapshot
    elif action == "withdraw":
        if model is OfficialLink:
            obj.published = dict(id=obj.target, revision=obj.revision, timing=None, stream=None)
        else:
            obj.published = None
    audit = dict(at=timezone.now().isoformat(), editor=user.pk, action=action, draft=snapshot)
    if model is OfficialLink:
        audit["sources"] = {key: getattr(obj, key + "_source") or getattr(obj, key)
                            for key in ("timing", "stream") if getattr(obj, key)}
    obj.history.append(audit)
    obj.save()
    if model is OfficialLink and action == "publish":
        rows = published(model)
        if len(wire(dict(schemaVersion=1, complete=True, count=len(rows), links=rows))) > 2_000_000:
            raise ValidationError(_("Превышен размер списка ссылок."))
    if model is Announcement and action == "publish":
        rows = published(model)
        if len(rows) > 100 or len(wire(message_feed(rows))) > 512000:
            raise ValidationError(_("Превышен размер ленты. Отзовите устаревшие сообщения."))
