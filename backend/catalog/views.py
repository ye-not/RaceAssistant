from django.http import JsonResponse

from .models import Circuit


def catalog(request, version, circuit_id=None):
    if request.method not in {"GET", "HEAD"}:
        return JsonResponse(
            {"error": "method_not_allowed"}, status=405, headers={"Allow": "GET, HEAD"}
        )
    if version != "1":
        return JsonResponse({"error": "unsupported_version"}, status=400)

    circuits = Circuit.objects.filter(is_public=True).values("id", "name")
    if circuit_id is None:
        return JsonResponse({"schemaVersion": 1, "items": list(circuits.order_by("id"))})

    circuit = circuits.filter(pk=circuit_id).first()
    if circuit is None:
        return JsonResponse({"error": "not_found"}, status=404)
    return JsonResponse({"schemaVersion": 1, "item": circuit})
