from django.urls import path

from catalog.views import catalog

urlpatterns = [
    path("v<str:version>/catalog", catalog, name="catalog"),
    path("v<str:version>/catalog/<uuid:circuit_id>", catalog, name="circuit"),
]
