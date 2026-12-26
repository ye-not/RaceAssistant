from uuid import UUID
from datetime import date, datetime, time, timedelta, timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from django.core.exceptions import ValidationError
from django.forms.utils import from_current_timezone
from django.utils.timezone import override

from .models import Revision, Session


def record(draft, user, source=None):
    rows = [
        dict(id=str(row.uid), title=row.title, start=row.start.isoformat(), end=row.end.isoformat(),
             minutes=row.minutes, next_day=row.next_day, **row.attributes())
        for row in draft.rows.all()
    ]
    Revision.objects.create(
        draft=draft, number=draft.revision, editor=user, created=draft.updated,
        restored_from=source, snapshot=dict(
            series=draft.series, stage=draft.stage, day=draft.day.isoformat(),
            zone=draft.zone, author_id=draft.author_id, rows=rows,
        ),
    )


def validate_interval(day, zone, row):
    with override(zone):
        try:
            finish_day = day + timedelta(days=int(row.next_day))
            start = from_current_timezone(datetime.combine(day, row.start))
            end = from_current_timezone(datetime.combine(finish_day, row.end))
        except (ValidationError, OverflowError) as error:
            raise ValidationError("Время отсутствует или неоднозначно в выбранном часовом поясе. Проверьте дату и часы.") from error
    elapsed = end.astimezone(timezone.utc) - start.astimezone(timezone.utc)
    if elapsed <= timedelta(0):
        raise ValidationError({"end": "Окончание должно быть позже начала. Для перехода через полночь отметьте «Финиш завтра»."})
    if elapsed.total_seconds() != row.minutes * 60:
        raise ValidationError({"minutes": "Длительность не совпадает с интервалом в выбранном часовом поясе."})


def checked_rows(draft, data):
    try:
        if data["author_id"] != draft.author_id or not isinstance(data["rows"], list) or not data["rows"]:
            raise ValidationError("Некорректный снимок.")
        if not all(isinstance(data[key], str) and data[key].strip() for key in ("series", "stage", "zone")):
            raise ValidationError("Некорректное описание этапа.")
        draft.series = data["series"]
        draft.stage = data["stage"]
        draft.day = date.fromisoformat(data["day"])
        draft.zone = data["zone"]
        draft.full_clean()
        zone = ZoneInfo(draft.zone)
        rows = []
        seen = set()
        for item in data["rows"]:
            if (not isinstance(item["title"], str) or not item["title"].strip()
                    or type(item["minutes"]) is not int or type(item["next_day"]) is not bool):
                raise ValidationError("Некорректная сессия.")
            uid = UUID(str(item["id"]))
            if not uid.int or uid in seen:
                raise ValidationError("Ошибка идентификаторов сессий.")
            seen.add(uid)
            row = Session(draft=draft, uid=uid, title=item["title"], start=time.fromisoformat(item["start"]),
                          end=time.fromisoformat(item["end"]), next_day=item["next_day"], minutes=item["minutes"])
            # Older revisions predate all five attributes. Never default an
            # incomplete modern snapshot to public.
            if item.keys() & row.attributes().keys():
                if (type(item["isPublic"]) is not bool or not isinstance(item["kind"], str)
                        or not isinstance(item["venue"], str)):
                    raise ValidationError("Ошибка атрибутов активности.")
                row.kind, row.venue = item["kind"], item["venue"]
                row.is_public = item["isPublic"]
                row.roles, row.classes = item["roles"], item["classes"]
            if row.start.tzinfo or row.end.tzinfo or row.start.microsecond or row.end.microsecond:
                raise ValidationError("Требуется местное время.")
            row.full_clean(exclude=["uid"])
            validate_interval(draft.day, zone, row)
            rows.append(row)
        if Session.objects.filter(uid__in=seen).exclude(draft=draft).exists():
            raise ValidationError("Сессия другого черновика.")
        return rows
    except (ValueError, KeyError, TypeError, OverflowError, ZoneInfoNotFoundError) as error:
        raise ValidationError("Повреждённая версия.") from error


def restore_locked(draft, version, user):
    """The admin holds the draft row lock throughout the restore transaction."""
    rows = checked_rows(draft, version.snapshot)
    draft.revision += 1
    draft.save()
    draft.rows.all().delete()
    Session.objects.bulk_create(rows)
    record(draft, user, source=version.number)
