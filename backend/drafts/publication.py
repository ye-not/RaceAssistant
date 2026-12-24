from django.http import JsonResponse
from django.views.decorators.http import require_safe

from .history import checked_rows
from .models import Publication


def publish_locked(draft, version, user):
    """Caller holds the draft lock and has checked admin rights and revision."""
    rows = checked_rows(draft, version.snapshot)
    # Copy only the public fields. Metadata and future editorial fields stay private.
    payload = {
        "series": draft.series, "stage": draft.stage, "day": draft.day.isoformat(),
        "zone": draft.zone, "version": version.number,
        "rows": [dict(title=row.title, start=row.start.isoformat(), end=row.end.isoformat(),
                      next_day=row.next_day, minutes=row.minutes) for row in rows],
    }
    Publication.objects.update_or_create(
        draft=draft, defaults=dict(revision=version, publisher=user, payload=payload),
    )


@require_safe
def schedules(request):
    items = [{"id": item.pk, **item.payload} for item in Publication.objects.order_by("pk")]
    return JsonResponse({"schemaVersion": 1, "items": items})
