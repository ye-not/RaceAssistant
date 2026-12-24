from datetime import date, time

from .models import Revision, Session


def record(draft, user, source=None):
    rows = [
        dict(title=row.title, start=row.start.isoformat(), end=row.end.isoformat(),
             minutes=row.minutes, next_day=row.next_day)
        for row in draft.rows.all()
    ]
    Revision.objects.create(
        draft=draft, number=draft.revision, editor=user, created=draft.updated,
        restored_from=source, snapshot=dict(
            series=draft.series, stage=draft.stage, day=draft.day.isoformat(),
            zone=draft.zone, author_id=draft.author_id, rows=rows,
        ),
    )


def restore_locked(draft, version, user):
    """The admin holds the draft row lock throughout the restore transaction."""
    data = version.snapshot
    draft.series = data["series"]
    draft.stage = data["stage"]
    draft.day = date.fromisoformat(data["day"])
    draft.zone = data["zone"]
    draft.revision += 1
    draft.full_clean()
    draft.save()
    draft.rows.all().delete()
    Session.objects.bulk_create([
        Session(draft=draft, title=row["title"], start=time.fromisoformat(row["start"]),
                end=time.fromisoformat(row["end"]), next_day=row["next_day"], minutes=row["minutes"])
        for row in data["rows"]
    ])
    record(draft, user, source=version.number)
