FROM python:3.14-slim-bookworm@sha256:4d84f2ac464feeb211ba2fdc3e8766446938404b01ab71b16171404119d20b85 AS runtime
WORKDIR /app
COPY requirements.txt .
RUN python -m pip install --no-cache-dir -r requirements.txt && python -m pip check
COPY manage.py openapi.json ./
COPY config/ config/
COPY catalog/ catalog/
COPY drafts/ drafts/
ENV PYTHONDONTWRITEBYTECODE=1
USER 65534:65534
CMD ["python", "manage.py", "test"]

FROM runtime AS production
USER root
RUN python -m pip install --no-cache-dir gunicorn==27.0.1 packaging==25.0 && python -m pip check
USER 65534:65534
ENV DJANGO_SETTINGS_MODULE=config.production
CMD ["gunicorn", "--no-control-socket", "--bind=0.0.0.0:8000", "--workers=2", "--graceful-timeout=25", "config.wsgi:application"]

FROM runtime AS checks
