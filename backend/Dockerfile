FROM python:3.14-slim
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
