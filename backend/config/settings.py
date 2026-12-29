"""Local catalog prototype. Use only a dedicated disposable PostgreSQL cluster."""

import os
import secrets
from pathlib import Path

from django.core.exceptions import ImproperlyConfigured

# A throwaway key is sufficient for a single local development process.
SECRET_KEY = os.environ.get("RA_SECRET_KEY") or secrets.token_urlsafe(64)
DEBUG = os.environ.get("RA_LOCAL_DEBUG") == "1"
LANGUAGE_CODE = "ru"
STATIC_URL = "/static/"
ALLOWED_HOSTS = ["localhost", "127.0.0.1", "testserver"]
ROOT_URLCONF = "config.urls"
MIDDLEWARE = [
    "django.middleware.security.SecurityMiddleware",
    "django.contrib.sessions.middleware.SessionMiddleware",
    "django.middleware.common.CommonMiddleware",
    "django.middleware.csrf.CsrfViewMiddleware",
    "django.contrib.auth.middleware.AuthenticationMiddleware",
    "django.contrib.messages.middleware.MessageMiddleware",
    "django.middleware.clickjacking.XFrameOptionsMiddleware",
]
TEMPLATES = [{
    "BACKEND": "django.template.backends.django.DjangoTemplates",
    "APP_DIRS": True,
    "OPTIONS": {"context_processors": [
        "django.template.context_processors.request",
        "django.contrib.auth.context_processors.auth",
        "django.contrib.messages.context_processors.messages",
    ]},
}]
APPEND_SLASH = False
INSTALLED_APPS = [
    "django.contrib.admin", "django.contrib.auth", "django.contrib.contenttypes",
    "django.contrib.sessions", "django.contrib.messages", "django.contrib.staticfiles",
    "catalog", "drafts",
]
AUTH_PASSWORD_VALIDATORS = [
    {"NAME": "django.contrib.auth.password_validation." + name}
    for name in ("UserAttributeSimilarityValidator", "MinimumLengthValidator",
                 "CommonPasswordValidator", "NumericPasswordValidator")
]
db_name = os.environ.get("RA_DB_NAME", "ra_backend")
if db_name not in {"ra_backend", "ra_web"}:
    raise ImproperlyConfigured("Use a dedicated local test database.")

socket = os.environ.get("RA_DB_SOCKET", "")
if not Path(socket).is_absolute() or "," in socket:
    raise ImproperlyConfigured("Set RA_DB_SOCKET to the dedicated Unix socket directory.")

DATABASES = {
    "default": {
        "ENGINE": "django.db.backends.postgresql",
        "HOST": socket,
        "PORT": os.environ.get("RA_DB_PORT", "55431"),
        "NAME": db_name,
        "TEST": {"NAME": "test_" + db_name},
        "USER": os.environ.get("RA_DB_USER", ""),
        "PASSWORD": os.environ.get("RA_DB_PASSWORD", ""),
    }
}

RA_CONTENT_INDEX = os.environ.get("RA_CONTENT_INDEX") or (
    Path(__file__).resolve().parents[2] / "Race Assistant" / "OfficialContent.plist"
)
