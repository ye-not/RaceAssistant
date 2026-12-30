from django.contrib import admin
from django.urls import path

from catalog.views import catalog
from catalog.content import links, updates
from drafts.publication import schedules, schedule_update, schedule_index

admin.site.site_header = "Race Assistant · Кабинет редактора"
admin.site.site_title = "Race Assistant"
admin.site.index_title = "Рабочая область"

urlpatterns = [
    path("v1/links", links, name="official_links"),
    path("v1/updates", updates, name="race_updates"),
    path("v2/schedules", schedule_index, name="schedule_index"),
    path("v2/schedules/<uuid:publication_id>", schedule_update, name="schedule_update"),
    path("v1/schedules", schedules, name="schedules"),
    path("editor/", admin.site.urls),
    path("v<str:version>/catalog", catalog, name="catalog"),
    path("v<str:version>/catalog/<uuid:circuit_id>", catalog, name="circuit"),
]
