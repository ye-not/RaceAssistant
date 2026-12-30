"""Only behind the dedicated TLS proxy. All configuration is mandatory."""
import logging
import plistlib
import re

from .settings import *  # noqa: F403

# Fail at preflight, before migrations, if the editor would have no targets.
def validate_content_index(path):
    try:
        rows = plistlib.loads(Path(path).read_bytes())
        identifiers = {row["id"] for row in rows}
        if (len(identifiers) != len(rows)
                or not all(isinstance(row["label"], str) and row["label"].strip() for row in rows)
                or not {"stage", "series", "circuit"} <= {key.partition(":")[0] for key in identifiers}):
            raise ValueError
    except (OSError, ValueError, TypeError, KeyError, AttributeError, plistlib.InvalidFileException) as exc:
        raise ImproperlyConfigured("Missing or invalid RA_CONTENT_INDEX") from exc


validate_content_index(RA_CONTENT_INDEX)
DEBUG = False
SECRET_KEY = Path(os.environ["RA_KEY_FILE"]).read_text().strip()
if len(SECRET_KEY) < 64 or len(set(SECRET_KEY)) < 10:
    raise ImproperlyConfigured("Generate a fresh application key")
domain = os.environ["RA_DOMAIN"]
if not re.fullmatch(r"(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}", domain):
    raise ImproperlyConfigured("Expected a DNS domain")
ALLOWED_HOSTS = ["api." + domain, "editor." + domain]
SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")
SECURE_SSL_REDIRECT = True
SECURE_HSTS_SECONDS = 31536000
SECURE_HSTS_INCLUDE_SUBDOMAINS = True
SECURE_HSTS_PRELOAD = True
SESSION_COOKIE_SECURE = CSRF_COOKIE_SECURE = True
SESSION_COOKIE_NAME = "__Host-sessionid"
CSRF_COOKIE_NAME = "__Host-csrftoken"
SESSION_COOKIE_SAMESITE = "Strict"
STATIC_ROOT = "/static"
MEDIA_ROOT = "/media"


# Keep paths, request headers and tracebacks out of persistent logs.
class SafeFormatter(logging.Formatter):
    def format(self, record):
        return f"{record.levelname} django"


LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "formatters": {"safe": {"()": SafeFormatter}},
    "handlers": {"stderr": {"class": "logging.StreamHandler", "formatter": "safe"}},
    "loggers": {
        name: {"handlers": ["stderr"], "level": "WARNING", "propagate": False}
        for name in ("django", "django.server")
    },
}


def host_routes(get_response):
    from django.http import HttpResponseNotFound

    def route(request):
        host = request.get_host().partition(":")[0]
        prefix = ("/v1/", "/v2/") if host == ALLOWED_HOSTS[0] else ("/editor/",)
        if host not in ALLOWED_HOSTS or not request.path_info.startswith(prefix):
            return HttpResponseNotFound()
        return get_response(request)

    return route


MIDDLEWARE = [MIDDLEWARE[0], "config.production.host_routes", *MIDDLEWARE[1:]]
