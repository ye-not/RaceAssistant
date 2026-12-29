import uuid

from django.core.exceptions import ValidationError
from django.core.validators import RegexValidator, URLValidator
from django.db import models
from django.utils.translation import gettext_lazy as _


class Circuit(models.Model):
    id = models.UUIDField(primary_key=True, default=uuid.uuid4, editable=False)
    name = models.CharField(max_length=200)
    is_public = models.BooleanField(default=False)


def public_url(value):
    from urllib.parse import urlsplit
    URLValidator(schemes=["https"])(value)
    try:
        parts = urlsplit(value)
        if any(c.isspace() for c in value) or parts.username is not None or parts.port == 0 or "\\" in value:
            raise ValueError
    except ValueError:
        raise ValidationError(_("Нужен корректный адрес HTTPS без учётных данных."))


class Editorial(models.Model):
    revision = models.PositiveIntegerField(_("Редакция"), default=0, editable=False)
    published = models.JSONField(default=None, null=True, editable=False)
    history = models.JSONField(default=list, editable=False)

    class Meta:
        abstract = True


class OfficialLink(Editorial):
    target = models.CharField(_("Объект каталога"), max_length=128, unique=True)
    timing = models.URLField(_("Тайминг"), max_length=1024, blank=True, validators=[public_url])
    stream = models.URLField(_("Трансляция"), max_length=1024, blank=True, validators=[public_url])

    timing_source = models.URLField(_("Источник тайминга, если отличается"), max_length=1024, blank=True,
                                    validators=[public_url])
    stream_source = models.URLField(_("Источник трансляции, если отличается"), max_length=1024, blank=True,
                                    validators=[public_url])

    class Meta:
        verbose_name = _("официальная ссылка")
        verbose_name_plural = _("Официальные ссылки")
        permissions = [("publish_officiallink", "Публикация и отзыв официальных ссылок")]

    def __str__(self):
        return self.target

    def snapshot(self):
        return dict(id=self.target, revision=self.revision, timing=self.timing or None, stream=self.stream or None)


version = RegexValidator(r"^[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}\Z", _("Пример версии 0.2.0"))


class Announcement(Editorial):
    uid = models.UUIDField(default=uuid.uuid4, unique=True, editable=False)
    category = models.CharField(_("Категория"), max_length=20, choices=[
        ("championship", _("Чемпионат")), ("competition", _("Соревнования")),
        ("schedule", _("Расписание")), ("app", _("Приложение")),
        ("info", _("Информация")), ("maintenance", _("Технические работы"))])
    title = models.CharField(_("Заголовок"), max_length=120)
    summary = models.CharField(_("Краткий текст"), max_length=350)
    body = models.TextField(_("Сообщение"), max_length=12000)
    image = models.URLField(_("Изображение"), max_length=1024, blank=True, validators=[public_url])
    starts = models.DateTimeField(_("Начало показа"))
    ends = models.DateTimeField(_("Конец показа"))
    priority = models.IntegerField(_("Приоритет"), default=0)
    hide = models.BooleanField(_("Скрывать после прочтения"), default=True)
    dismissible = models.BooleanField(_("Разрешить скрытие"), default=True)
    roles = models.CharField(_("Роли через запятую"), blank=True, max_length=512,
                             help_text=_("spectator, athlete, official, SC, LC, MC. Отбор на устройстве, все сообщения публичны."))
    subscriptions = models.TextField(_("Серии по одной на строку"), blank=True, max_length=2048)
    action = models.CharField(_("Действие"), max_length=12, blank=True, choices=[
        ("history", _("История версий")), ("series", _("Чемпионат")), ("stage", _("Этап")),
        ("circuit", _("Автодром")), ("external", _("Внешняя ссылка"))])
    value = models.CharField(_("Точное название или HTTPS-адрес"), max_length=1024, blank=True)
    minimum = models.CharField(_("Минимальная версия"), max_length=17, blank=True, validators=[version])
    maximum = models.CharField(_("Максимальная версия"), max_length=17, blank=True, validators=[version])

    class Meta:
        verbose_name = _("сообщение Race Updates")
        verbose_name_plural = _("Race Updates")
        permissions = [("publish_announcement", "Публикация и отзыв Race Updates")]

    def __str__(self):
        return self.title

    def clean(self):
        if self.starts and self.ends and self.starts.replace(microsecond=0) >= self.ends.replace(microsecond=0):
            raise ValidationError({"ends": _("Конец показа должен быть позже начала.")})
        if bool(self.value) != (self.action not in ("", "history")):
            raise ValidationError({"value": _("Проверьте назначение выбранного действия.")})
        if self.action == "external" and self.value:
            public_url(self.value)
        if self.minimum and self.maximum:
            version(self.minimum)
            version(self.maximum)
            if tuple(map(int, self.minimum.split("."))) > tuple(map(int, self.maximum.split("."))):
                raise ValidationError({"maximum": _("Проверьте диапазон версий.")})
        if self.roles and not self.roles.strip(" ,"):
            raise ValidationError({"roles": _("Укажите коды ролей.")})

    def snapshot(self):
        from datetime import UTC
        def stamp(t):
            return t.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
        audience = {}
        if self.roles:
            audience["roles"] = [s.strip() for s in self.roles.split(",") if s.strip()]
        if self.subscriptions:
            audience["subscriptions"] = [s.strip() for s in self.subscriptions.splitlines() if s.strip()]
        return dict(id=str(self.uid), revision=self.revision, type=self.category, title=self.title,
                    summary=self.summary, body=self.body, imageURL=self.image or None,
                    publishAt=stamp(self.starts), expiresAt=stamp(self.ends), priority=self.priority,
                    enabled=True, hideAfterRead=self.hide, dismissible=self.dismissible,
                    action=dict(kind=self.action, value=self.value or None) if self.action else None,
                    audience=audience or None, minAppVersion=self.minimum or None, maxAppVersion=self.maximum or None)
