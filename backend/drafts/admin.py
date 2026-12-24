from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from django.contrib import admin
from django.core.exceptions import ValidationError
from django.forms import BaseInlineFormSet
from django.forms.utils import from_current_timezone
from django.utils.timezone import override

from django import forms
from django.core.exceptions import PermissionDenied
from django.db import transaction
from django.http import HttpResponse, HttpResponseNotAllowed
from django.shortcuts import get_object_or_404, redirect, render
from django.urls import path

from .history import record, restore_locked
from .models import Draft, Session


class DraftForm(forms.ModelForm):
    expected = forms.IntegerField(widget=forms.HiddenInput, required=False)

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.initial["expected"] = self.instance.revision

    def clean(self):
        data = super().clean()
        if self.instance.pk:
            # Django Admin wraps change-form POSTs, including inlines, in atomic().
            current = Draft.objects.select_for_update().get(pk=self.instance.pk)
            if data.get("expected") != current.revision or current.revision != self.instance.revision:
                raise ValidationError("Черновик уже изменён. Откройте свежую версию и сравните правки.")
        return data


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
    form = DraftForm
    fields = ("series", "stage", ("day", "zone"), "expected")
    save_on_top = True

    def get_queryset(self, request):
        drafts = super().get_queryset(request)
        return drafts if request.user.is_superuser else drafts.filter(author=request.user)

    def has_add_permission(self, request):
        return super().has_add_permission(request) and request.user.has_perm("drafts.add_session")

    def has_change_permission(self, request, obj=None):
        return super().has_change_permission(request, obj) and request.user.has_perm("drafts.change_session")

    def save_model(self, request, obj, form, change):
        if change:
            obj.revision += 1
        else:
            obj.author = request.user
        super().save_model(request, obj, form, change)

    def save_related(self, request, form, formsets, change):
        super().save_related(request, form, formsets, change)
        record(form.instance, request.user)
        self.message_user(request, f"Проверка пройдена. Сессий в черновике — {form.instance.rows.count()}.")

    def has_delete_permission(self, request, obj=None):
        return False

    def get_urls(self):
        view = self.admin_site.admin_view(self.versions)
        return [
            path("<int:pk>/versions/", view, name="draft_versions"),
            path("<int:pk>/versions/<int:number>/", view, name="draft_version"),
        ] + super().get_urls()

    @transaction.atomic
    def versions(self, request, pk, number=None):
        if request.method not in ("GET", "POST"):
            return HttpResponseNotAllowed(["GET", "POST"])
        drafts = self.get_queryset(request)
        if request.method == "POST":
            if number is None or not request.user.is_superuser:
                raise PermissionDenied
            drafts = drafts.select_for_update()
        draft = get_object_or_404(drafts, pk=pk)
        if not self.has_view_or_change_permission(request, draft):
            raise PermissionDenied
        if not (request.user.has_perm("drafts.view_session") or request.user.has_perm("drafts.change_session")):
            raise PermissionDenied
        versions = draft.versions.select_related("editor")
        selected = get_object_or_404(versions, number=number) if number is not None else None
        if request.method == "POST":
            if not self.has_change_permission(request, draft):
                raise PermissionDenied
            if request.POST.get("expected") != str(draft.revision):
                return HttpResponse("Версия изменилась. Обновите историю перед восстановлением.", status=409)
            restore_locked(draft, selected, request.user)
            self.log_change(request, draft, f"Восстановлена версия {number} как {draft.revision}")
            self.message_user(request, f"Создана версия {draft.revision} из версии {number}.")
            return redirect("admin:draft_versions", pk)
        return render(request, "admin/drafts/versions.html", {
            **self.admin_site.each_context(request), "title": f"Версии · {draft}",
            "draft": draft, "versions": versions, "selected": selected,
        })
