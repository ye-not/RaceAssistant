from zoneinfo import available_timezones

from django.conf import settings
from django.core.validators import MinValueValidator
from django.db import models


def zones():
    return [(zone, zone) for zone in sorted(available_timezones())]


class Draft(models.Model):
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
    draft = models.ForeignKey(Draft, on_delete=models.CASCADE, related_name="rows")
    title = models.CharField("Активность", max_length=160)
    start = models.TimeField("Начало")
    end = models.TimeField("Окончание")
    next_day = models.BooleanField("Финиш завтра", default=False)
    minutes = models.PositiveIntegerField("Минуты", validators=[MinValueValidator(1)])

    class Meta:
        verbose_name = "сессия"
        verbose_name_plural = "Сессии"
        ordering = ["start", "pk"]

    def __str__(self):
        return self.title
