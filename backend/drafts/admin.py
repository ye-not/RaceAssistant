from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from django.contrib import admin
from django.core.exceptions import ValidationError
from django.forms import BaseInlineFormSet

from django import forms
from django.core.exceptions import PermissionDenied
from django.db import transaction
from django.http import HttpResponse, HttpResponseNotAllowed
from django.shortcuts import get_object_or_404, redirect, render
from django.urls import path

from .history import record, restore_locked, validate_interval
from .models import Draft, Session, Publication
from .publication import changes, normalized, projections, publish_locked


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
        if self.instance.pk:
            ids = [form.instance.pk for form in self.initial_forms]
            current = set(self.instance.rows.values_list("pk", flat=True))
            if len(ids) != len(current) or set(ids) != current:
                raise ValidationError("Неполный набор сессий. Обновите страницу.")
        for form in self.forms:
            if not form.cleaned_data or form.cleaned_data.get("DELETE") or form.errors:
                continue
            try:
                validate_interval(day, zone, form.instance)
            except ValidationError as error:
                form.add_error(None, error)


class Codes(forms.CharField):
    def __init__(self, label):
        super().__init__(label=label, required=False, help_text="Через запятую")

    def prepare_value(self, value):
        return ", ".join(value) if isinstance(value, list) else value

    def to_python(self, value):
        value = super().to_python(value)
        return [v.strip() for v in value.split(",")] if value else []


class SessionForm(forms.ModelForm):
    roles = Codes("Коды ролей")
    classes = Codes("Коды классов")


class SessionInline(admin.TabularInline):
    form = SessionForm
    model = Session
    formset = ScheduleRows
    min_num = 1
    extra = 0

    def get_formset(self, request, obj=None, **kwargs):
        return super().get_formset(request, obj, validate_min=True, **kwargs)


def comparison(base, target):
    diff = changes(base, target)
    before = {item["id"]: item for item in base["rows"]} if base else {}
    after = {item["id"]: item for item in target["rows"]}
    return [(label, [(before.get(uid), after.get(uid)) for uid in diff[key]])
            for label, key in [("Добавлены", "added"), ("Изменены", "changed"),
                               ("Отменены", "cancelled")]]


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
            path("<int:pk>/releases/", self.admin_site.admin_view(self.releases), name="draft_releases"),
            path("<int:pk>/releases/<int:number>/", self.admin_site.admin_view(self.releases),
                 name="draft_release"),
            path("<int:pk>/versions/<int:number>/publish/", self.admin_site.admin_view(self.publish),
                 name="draft_publish"),
            path("<int:pk>/versions/", view, name="draft_versions"),
            path("<int:pk>/versions/<int:number>/", view, name="draft_version"),
        ] + super().get_urls()

    @transaction.atomic
    def releases(self, request, pk, number=None):
        if request.method not in ("GET", "POST"):
            return HttpResponseNotAllowed(["GET", "POST"])
        if not request.user.is_superuser:
            raise PermissionDenied
        drafts = self.get_queryset(request)
        if request.method == "POST":
            drafts = drafts.select_for_update()
        draft = get_object_or_404(drafts, pk=pk)
        if not self.has_change_permission(request, draft):
            raise PermissionDenied
        publication = get_object_or_404(Publication, draft=draft)
        versions = publication.releases.select_related("publisher", "revision")
        current = versions.get(revision=publication.revision)
        selected = get_object_or_404(versions, number=number) if number is not None else current
        if request.method == "POST":
            if number is None or request.POST.get("confirm") != "publish":
                return HttpResponse("Не подтверждена публикация.", status=400)
            if (request.POST.get("expected") != str(draft.revision)
                    or request.POST.get("current") != str(current.id)):
                return HttpResponse("Обновите историю перед откатом.", status=409)
            if selected.legacy or selected.pk == current.pk:
                return HttpResponse("Эта версия недоступна для отката.", status=422)
            try:
                with transaction.atomic():
                    source = selected.revision
                    # The immutable release, not today's editable draft, is authoritative.
                    if source.draft_id != draft.pk or source.number != selected.number:
                        raise ValidationError("Версия не соответствует черновику.")
                    # Restore private rows from that draft too, but never trust
                    # the draft to alter the immutable public projection.
                    _, projection = projections(draft, source)
                    expected = dict(selected.payload, rows=[normalized(r) for r in selected.payload["rows"]])
                    if projection != expected:
                        raise ValidationError("Версия не соответствует публикации.")
                    restore_locked(draft, source, request.user)
                    new = publish_locked(draft, draft.versions.get(number=draft.revision), request.user)
                    self.log_change(request, draft, f"Откат публикации № {current.number} к № {number}. "
                                                    f"Опубликована новая версия № {new.number}.")
            except ValidationError:
                return HttpResponse("Ошибка проверки. Публикация не изменена.", status=422)
            return redirect("admin:draft_release", pk, new.number)

        base = None
        differences = None
        if "base" in request.GET:
            try:
                base_number = int(request.GET["base"])
                if not 0 < base_number <= 2147483647:
                    raise ValueError
            except ValueError:
                return HttpResponse("Неверная версия.", status=400)
            base = get_object_or_404(versions, number=base_number)
            if not selected.legacy and not base.legacy:
                differences = comparison(base.payload, selected.payload)
        return render(request, "admin/drafts/releases.html", {
            **self.admin_site.each_context(request), "title": f"История публикаций · {draft}",
            "draft": draft, "versions": versions, "selected": selected, "current": current,
            "base": base, "differences": differences,
        })

    @transaction.atomic
    def publish(self, request, pk, number):
        if request.method != "POST":
            return HttpResponseNotAllowed(["POST"])
        if not request.user.is_superuser:
            raise PermissionDenied
        draft = get_object_or_404(self.get_queryset(request).select_for_update(), pk=pk)
        if not self.has_change_permission(request, draft):
            raise PermissionDenied
        if number != draft.revision or request.POST.get("expected") != str(number):
            return HttpResponse("Обновите черновик перед публикацией.", status=409)
        version = get_object_or_404(draft.versions, number=number)
        if not Publication.objects.filter(draft=draft, revision=version).exists():
            try:
                publish_locked(draft, version, request.user)
            except ValidationError:
                return HttpResponse("Проверка версии не пройдена.", status=422)
            self.log_change(request, draft, f"Опубликована версия {number}")
        return redirect("admin:draft_versions", pk)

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
            try:
                with transaction.atomic():
                    restore_locked(draft, selected, request.user)
            except ValidationError:
                return HttpResponse("Версия не прошла проверку. Черновик сохранён без изменений.", status=422)
            self.log_change(request, draft, f"Восстановлена версия {number} как {draft.revision}")
            self.message_user(request, f"Создана версия {draft.revision} из версии {number}.")
            return redirect("admin:draft_versions", pk)
        differences = None
        warning = None
        if selected and selected.number == draft.revision and request.user.is_superuser:
            current = Publication.objects.filter(draft=draft).first()
            previous = current.releases.first() if current else None
            try:
                _, proposed = projections(draft, selected)
                if previous and previous.legacy:
                    warning = "Архив без идентификаторов. Сравнение невозможно, проверьте все строки."
                else:
                    differences = comparison(previous.payload if previous else None, proposed)
            except ValidationError:
                warning = "Версия не готова к публикации. Проверьте поля и наличие публичных сессий."
        return render(request, "admin/drafts/versions.html", {
            "differences": differences, "warning": warning,
            **self.admin_site.each_context(request), "title": f"Версии · {draft}",
            "draft": draft, "versions": versions, "selected": selected,
        })
