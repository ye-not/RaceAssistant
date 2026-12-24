from uuid import UUID

from django.db import transaction
from django.http import JsonResponse
from django.views.decorators.cache import never_cache
from django.views.decorators.http import require_safe

from .history import checked_rows
from .models import Publication, Release


@transaction.atomic
def publish_locked(draft, version, user):
    """Caller holds the draft lock and has checked admin rights and revision."""
    rows = checked_rows(draft, version.snapshot)
    # Copy only public fields. v1 retains its original response shape.
    payload = {
        "series": draft.series, "stage": draft.stage, "day": draft.day.isoformat(),
        "zone": draft.zone, "version": version.number,
        "rows": [dict(title=row.title, start=row.start.isoformat(), end=row.end.isoformat(),
                      next_day=row.next_day, minutes=row.minutes) for row in rows],
    }
    publication, _ = Publication.objects.update_or_create(
        draft=draft, defaults=dict(revision=version, publisher=user, payload=payload),
    )
    identified = [dict(item, id=str(row.uid)) for item, row in zip(payload["rows"], rows, strict=True)]
    return Release.objects.create(publication=publication, revision=version, number=version.number,
                                  payload=dict(payload, rows=identified), publisher=user,
                                  published_at=publication.published_at)


def changes(before, after):
    """Compare by UUID, ignoring row order and publication metadata."""
    old = {row["id"]: row for row in before["rows"]} if before else {}
    new = {row["id"]: row for row in after["rows"]}
    moved = before and any(before[key] != after[key] for key in ("day", "zone"))
    return {
        "added": sorted(new.keys() - old.keys()),
        "changed": sorted(key for key in new.keys() & old.keys() if moved or old[key] != new[key]),
        "cancelled": sorted(old.keys() - new.keys()),
    }


@never_cache
@require_safe
def schedule_update(request, publication_id):
    releases = Release.objects.filter(publication_id=publication_id, legacy=False)
    current = releases.first()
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
    items = [{"id": item.pk, **item.payload} for item in Publication.objects.order_by("pk")]
    return JsonResponse({"schemaVersion": 1, "items": items})
