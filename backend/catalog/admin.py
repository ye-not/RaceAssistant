import json

from django import forms
from django.contrib import admin
from django.core.exceptions import ValidationError
from django.http import HttpResponse
from django.utils.html import format_html
from django.utils.translation import gettext_lazy as _

from .content import allowed, save_content, targets
from .models import OfficialLink, Announcement


class EditorialForm(forms.ModelForm):
    expected = forms.IntegerField(widget=forms.HiddenInput, initial=0)
    operation = forms.ChoiceField(label=_("При сохранении"), choices=[
        ("draft", _("Сохранить черновик")), ("publish", _("Опубликовать редакцию")),
        ("withdraw", _("Отозвать публикацию"))])

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.initial["expected"] = self.instance.revision
        if not self.can_publish:
            self.fields["operation"].choices = self.fields["operation"].choices[:1]
        if "target" in self.fields:
            self.fields["operation"].help_text = _(
                "Публикация заменяет оба адреса. Пустое поле снимает адрес на этом уровне. "
                "Перед публикацией проверьте источники. Дата и автор фиксируются в истории."
            )
            self.fields["target"] = forms.ChoiceField(label=_("Объект каталога"),
                choices=[("", "—"), *sorted(targets().items(), key=lambda pair: pair[1])],
                disabled=bool(self.instance.pk))

    def clean_expected(self):
        value = self.cleaned_data["expected"]
        if value != self.instance.revision:
            raise ValidationError(_("Данные изменились. Откройте свежую редакцию."))
        return value


class EditorialAdmin(admin.ModelAdmin):
    form = EditorialForm
    readonly_fields = ("revision", "status", "preview", "versions")
    actions = None

    def get_form(self, request, obj=None, **kwargs):
        form = super().get_form(request, obj, **kwargs)
        return type("AuthorizedForm", (form,), {"can_publish": allowed(request.user, self.model, "publish")})

    def has_delete_permission(self, request, obj=None):
        return False

    def has_add_permission(self, request):
        return super().has_add_permission(request) and self.has_change_permission(request)

    @admin.display(description=_("Опубликовано"))
    def status(self, obj):
        return obj.published["revision"] if obj.published and (
            isinstance(obj, Announcement) or obj.published["timing"] or obj.published["stream"]) else "—"

    @admin.display(description=_("Просмотр сохранённого черновика"))
    def preview(self, obj):
        if not obj.pk:
            return _("Сохраните черновик для просмотра.")
        if isinstance(obj, OfficialLink):
            return format_html("<p>{}</p><p>{}</p>", obj.timing or "—", obj.stream or "—")
        return format_html("<h2>{}</h2><strong>{}</strong><p style='white-space:pre-wrap'>{}</p>",
                           obj.title, obj.summary, obj.body)

    @admin.display(description=_("История редакций и публикаций"))
    def versions(self, obj):
        return format_html("<details><summary>{}</summary><pre>{}</pre></details>",
                           len(obj.history), json.dumps(obj.history[::-1], ensure_ascii=False, indent=2))

    def save_model(self, request, obj, form, change):
        save_content(obj, request.user, form.cleaned_data["operation"], form.cleaned_data["expected"])

    def changeform_view(self, request, *args, **kwargs):
        try:
            return super().changeform_view(request, *args, **kwargs)
        except ValidationError as exc:
            return HttpResponse(" ".join(exc.messages), status=409, content_type="text/plain")


@admin.register(OfficialLink)
class LinkAdmin(EditorialAdmin):
    list_display = ("object_name", "revision", "status")
    search_fields = ("target", "timing", "stream")

    @admin.display(description=_("Объект"))
    def object_name(self, obj):
        return targets().get(obj.target, obj.target)


@admin.register(Announcement)
class AnnouncementAdmin(EditorialAdmin):
    list_display = ("title", "category", "revision", "status", "starts", "ends", "priority")
    list_filter = ("category",)
    search_fields = ("title", "body")
