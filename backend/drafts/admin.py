from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from django.contrib import admin
from django.core.exceptions import ValidationError
from django.forms import BaseInlineFormSet
from django.forms.utils import from_current_timezone
from django.utils.timezone import override

from .models import Draft, Session


class ScheduleRows(BaseInlineFormSet):
    def clean(self):
        super().clean()
        day = self.instance.day
        if not day or not self.instance.zone:
            return  # The parent form reports the missing fields.
        try:
            zone = ZoneInfo(self.instance.zone)
        except (ValueError, ZoneInfoNotFoundError):
            return  # Invalid choice on the parent form.
        with override(zone):
            for form in self.forms:
                row = form.cleaned_data
                if not row or row.get("DELETE") or form.errors:
                    continue
                try:
                    finish_day = day + timedelta(days=int(row["next_day"]))
                    start = from_current_timezone(datetime.combine(day, row["start"]))
                    end = from_current_timezone(datetime.combine(finish_day, row["end"]))
                except (ValidationError, OverflowError):
                    form.add_error(None, "Время отсутствует или неоднозначно в выбранном часовом поясе. Проверьте дату и часы.")
                    continue
                elapsed = end.astimezone(timezone.utc) - start.astimezone(timezone.utc)
                if elapsed <= timedelta(0):
                    form.add_error("end", "Окончание должно быть позже начала. Для перехода через полночь отметьте «Финиш завтра».")
                elif elapsed.total_seconds() != row["minutes"] * 60:
                    form.add_error("minutes", "Длительность не совпадает с интервалом в выбранном часовом поясе.")


class SessionInline(admin.TabularInline):
    model = Session
    formset = ScheduleRows
    min_num = 1
    extra = 0

    def get_formset(self, request, obj=None, **kwargs):
        return super().get_formset(request, obj, validate_min=True, **kwargs)


@admin.register(Draft)
class DraftAdmin(admin.ModelAdmin):
    list_display = ("stage", "series", "day", "zone", "author", "updated")
    search_fields = ("series", "stage")
    list_filter = ("series",)
    inlines = [SessionInline]
    fields = ("series", "stage", ("day", "zone"))
    save_on_top = True

    def get_queryset(self, request):
        drafts = super().get_queryset(request)
        return drafts if request.user.is_superuser else drafts.filter(author=request.user)

    def has_add_permission(self, request):
        return super().has_add_permission(request) and request.user.has_perm("drafts.add_session")

    def has_change_permission(self, request, obj=None):
        return super().has_change_permission(request, obj) and request.user.has_perm("drafts.change_session")

    def save_model(self, request, obj, form, change):
        if not change:
            obj.author = request.user
        super().save_model(request, obj, form, change)

    def save_related(self, request, form, formsets, change):
        super().save_related(request, form, formsets, change)
        self.message_user(request, f"Проверка пройдена. Сессий в черновике — {form.instance.rows.count()}.")
