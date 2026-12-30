from hashlib import sha256
from uuid import UUID

from django.http import HttpResponseNotModified
from django.utils.http import parse_etags

from django.core.exceptions import ValidationError
from django.db import transaction
from django.http import JsonResponse
from django.views.decorators.cache import never_cache
from django.views.decorators.http import require_safe

from .history import checked_rows
from .models import Publication, Release


def projections(draft, version):
    rows = [row for row in checked_rows(draft, version.snapshot) if row.is_public]
    if not rows:
        raise ValidationError("Нужна хотя бы одна публичная активность.")
    # Copy only public fields. v1 retains its original response shape.
    payload = {
        "series": draft.series, "stage": draft.stage, "day": draft.day.isoformat(),
        "zone": draft.zone, "version": version.number,
        "rows": [dict(title=row.title, start=row.start.isoformat(), end=row.end.isoformat(),
                      next_day=row.next_day, minutes=row.minutes) for row in rows],
    }
    identified = [dict(item, id=str(row.uid), **row.attributes())
                  for item, row in zip(payload["rows"], rows, strict=True)]
    return payload, dict(payload, rows=identified)


@transaction.atomic
def publish_locked(draft, version, user):
    """Caller holds the draft lock and has checked admin rights and revision."""
    payload, full = projections(draft, version)
    publication, _ = Publication.objects.update_or_create(
        draft=draft, defaults=dict(revision=version, publisher=user, payload=payload),
    )
    return Release.objects.create(publication=publication, revision=version, number=version.number,
                                  payload=full, publisher=user,
                                  published_at=publication.published_at)


def normalized(row):
    # A default-only upgrade of a legacy v2 row is not a schedule change.
    return {"kind": "other", "venue": "", "roles": [], "classes": [], "isPublic": True, **row}


def changes(before, after):
    """Compare by UUID, ignoring row order and publication metadata."""
    old = {row["id"]: row for row in before["rows"]} if before else {}
    new = {row["id"]: row for row in after["rows"]}
    moved = before and any(before[key] != after[key] for key in ("day", "zone"))
    return {
        "added": sorted(new.keys() - old.keys()),
        "changed": sorted(key for key in new.keys() & old.keys() if moved or normalized(old[key]) != normalized(new[key])),
        "cancelled": sorted(old.keys() - new.keys()),
    }


@never_cache
@require_safe
def schedule_update(request, publication_id):
    releases = Release.objects.filter(publication_id=publication_id, legacy=False)
    current = releases.select_related("publication").first()
    if current and current.publication.state != "active":
        return JsonResponse({"error": current.publication.state}, status=410)
    if current is None:
        return JsonResponse({"error": "not_found"}, status=404)
    previous = None
    if "since" in request.GET:
        try:
            if len(request.GET.getlist("since")) != 1:
                raise ValueError
            known = UUID(request.GET["since"])
        except ValueError:
            return JsonResponse({"error": "invalid_version"}, status=400)
        previous = releases.filter(pk=known, number__lte=current.number).first()
        if previous is None:
            return JsonResponse({"error": "unknown_version"}, status=409)
    return JsonResponse({
        "schemaVersion": 2, "id": publication_id, "versionId": current.id,
        "changed": previous != current,
        "changes": changes(previous.payload if previous else None, current.payload),
        **current.payload,
    })


@require_safe
def schedules(request):
    items = [{"id": item.pk, **item.payload} for item in Publication.objects.filter(state="active").order_by("pk")]
    return JsonResponse({"schemaVersion": 1, "items": items})


@require_safe
def schedule_index(request):
    # Read identity, state and published version in one query. No draft join.
    rows = Release.objects.filter(legacy=False).select_related("publication").defer("payload", "publication__payload").order_by(
        "publication_id", "-number").distinct("publication_id")
    items = []
    for release in rows:
        pub = release.publication
        identity = None
        if pub.stage_key and pub.series_key and pub.circuit_key and pub.season:
            identity = dict(stageID=f"stage:{pub.stage_key}", seriesID=f"series:{pub.series_key}",
                            circuitID=f"circuit:{pub.circuit_key}", season=pub.season)
        items.append(dict(id=pub.pk, versionId=release.pk, version=release.number,
                          state=pub.state, identity=identity))
    response = JsonResponse(dict(schemaVersion=2, items=items))
    tag = '"' + sha256(response.content).hexdigest() + '"'
    if tag in parse_etags(request.headers.get("If-None-Match", "")):
        response = HttpResponseNotModified()
    response["ETag"] = tag
    response["Cache-Control"] = "no-cache"
    return response
