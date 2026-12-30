import uuid
from zoneinfo import available_timezones

from django.conf import settings
from django.core.exceptions import ValidationError
from django.core.validators import MinValueValidator
from django.db import models


def zones():
    return [(zone, zone) for zone in sorted(available_timezones())]


class Draft(models.Model):
    revision = models.PositiveIntegerField(default=1, editable=False)
    series = models.CharField("Серия", max_length=120)
    stage = models.CharField("Этап", max_length=160)
    day = models.DateField("Дата начала сессий")
    zone = models.CharField("Часовой пояс", max_length=64, choices=zones)
    author = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT,
                               verbose_name="Автор")
    updated = models.DateTimeField("Изменён", auto_now=True)

    class Meta:
        verbose_name = "черновик расписания"
        verbose_name_plural = "Черновики расписаний"
        ordering = ["-updated", "-pk"]

    def __str__(self):
        return f"{self.series} · {self.stage} · {self.day}"


class Session(models.Model):
    uid = models.UUIDField(default=uuid.uuid4, unique=True, editable=False)
    draft = models.ForeignKey(Draft, on_delete=models.CASCADE, related_name="rows")
    title = models.CharField("Активность", max_length=160)
    start = models.TimeField("Начало")
    end = models.TimeField("Окончание")
    next_day = models.BooleanField("Финиш завтра", default=False)
    minutes = models.PositiveIntegerField("Минуты", validators=[MinValueValidator(1)])

    kind = models.CharField("Тип", max_length=64, default="other", help_text="Для гонки укажите race")
    venue = models.CharField("Место", max_length=160, blank=True)
    roles = models.JSONField("Коды ролей", default=list, blank=True)
    classes = models.JSONField("Коды классов", default=list, blank=True)
    is_public = models.BooleanField("Публиковать", default=True, choices=[(True, "Да"), (False, "Нет")])

    def clean(self):
        super().clean()
        for name in ("roles", "classes"):
            codes = getattr(self, name)
            if (not isinstance(codes, list)
                    or any(not isinstance(code, str) or not 1 <= len(code) <= 64
                           or "," in code or code.strip() != code or not code.isprintable() for code in codes)
                    or len(set(codes)) != len(codes)):
                raise ValidationError({name: "Укажите уникальные коды длиной до 64 символов."})
            setattr(self, name, sorted(codes))
        for name in ("kind", "venue"):
            text = getattr(self, name)
            if not isinstance(text, str) or text != text.strip() or not text.isprintable():
                raise ValidationError({name: "Укажите текст без пробелов по краям и управляющих символов."})

    def attributes(self):
        return dict(kind=self.kind, venue=self.venue, roles=self.roles,
                    classes=self.classes, isPublic=self.is_public)

    class Meta:
        verbose_name = "сессия"
        verbose_name_plural = "Сессии"
        ordering = ["start", "pk"]

    def __str__(self):
        return self.title


class Revision(models.Model):
    draft = models.ForeignKey(Draft, on_delete=models.PROTECT, related_name="versions")
    number = models.PositiveIntegerField()
    editor = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT, null=True)
    created = models.DateTimeField()
    snapshot = models.JSONField()
    restored_from = models.PositiveIntegerField(null=True)

    class Meta:
        ordering = ["-number"]
        constraints = [
            models.UniqueConstraint(fields=["draft", "number"], name="draft_revision_number")
        ]


class Publication(models.Model):
    """One stable public address, independent of session and draft primary keys."""
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    # Only an explicit publisher decision links a publication to the catalog.
    stage_key = models.UUIDField(null=True, unique=True, editable=False)
    series_key = models.UUIDField(null=True, editable=False)
    circuit_key = models.UUIDField(null=True, editable=False)
    season = models.CharField(max_length=80, default="", editable=False)
    state = models.CharField(max_length=12, default="active", editable=False,
                             choices=[(x, x) for x in ("active", "cancelled", "withdrawn")])
    draft = models.OneToOneField(Draft, on_delete=models.PROTECT)
    revision = models.OneToOneField(Revision, on_delete=models.PROTECT)
    payload = models.JSONField()
    published_at = models.DateTimeField(auto_now=True)
    publisher = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT)


class Release(models.Model):
    """Append-only snapshot. Publication is the current pointer and v1 projection."""
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    publication = models.ForeignKey(Publication, on_delete=models.PROTECT, related_name="releases")
    revision = models.OneToOneField(Revision, on_delete=models.PROTECT)
    number = models.PositiveIntegerField()
    payload = models.JSONField()
    published_at = models.DateTimeField()
    publisher = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.PROTECT)
    legacy = models.BooleanField(default=False)

    class Meta:
        ordering = ["-number"]
        constraints = [
            models.UniqueConstraint(fields=["publication", "number"], name="publication_version_number")
        ]
