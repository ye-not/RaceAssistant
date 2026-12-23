"""Local catalog prototype. Use only a dedicated disposable PostgreSQL cluster."""

import os
import secrets
from pathlib import Path

from django.core.exceptions import ImproperlyConfigured

# The local test client needs no persistent sessions or signed tokens.
SECRET_KEY = secrets.token_urlsafe(64)
ALLOWED_HOSTS = ["localhost", "127.0.0.1", "testserver"]
ROOT_URLCONF = "config.urls"
MIDDLEWARE = ["django.middleware.common.CommonMiddleware"]
APPEND_SLASH = False
INSTALLED_APPS = ["catalog"]

socket = os.environ.get("RA_DB_SOCKET", "")
if not Path(socket).is_absolute() or "," in socket:
    raise ImproperlyConfigured("Set RA_DB_SOCKET to the dedicated Unix socket directory.")

DATABASES = {
    "default": {
        "ENGINE": "django.db.backends.postgresql",
        "HOST": socket,
        "PORT": os.environ.get("RA_DB_PORT", "55431"),
        "NAME": "ra_backend",
        "TEST": {"NAME": "test_ra_backend"},
        "USER": os.environ.get("RA_DB_USER", ""),
        "PASSWORD": os.environ.get("RA_DB_PASSWORD", ""),
    }
}
