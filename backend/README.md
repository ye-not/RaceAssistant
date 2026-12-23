# Локальная проверка каталога · RA-020-07-A

Минимальный проект [C02](../docs/ARCHITECTURE_PROPOSALS.md) для RA-020-07.01–07.03. Один синтетический каталог автодромов. Тестовый клиент Django вызывает приложение внутри процесса. Публичный сервер, подключение iPhone, права организаций, публикация и синхронизация в этот этап не входят. API ещё не согласован.

## Проверка с нуля

Из каталога `backend/` выполните блок в отдельной оболочке обычного пользователя. Требуются Python 3.14 и PostgreSQL 16 с программами `initdb`, `pg_ctl`, `createdb` и `psql` в PATH. Проверено на Python 3.14.6 и PostgreSQL 16.2. Версии Django и драйвера закреплены в [requirements.txt](requirements.txt).

Каждый запуск создаёт приватный временный каталог, кластер без TCP, пустую БД `ra_backend` и отдельную `test_ra_backend`. Роль локального пользователя в этом временном кластере может создавать тестовые базы. Не подключайте существующее хранилище. После завершения кластер останавливается, каталог с окружением и журналом остаётся во временной области ОС.

```sh
(
  set -eu
  umask 077
  unset PGHOST PGHOSTADDR PGPORT PGDATABASE PGUSER PGPASSWORD PGSERVICE PGSERVICEFILE PGOPTIONS
  unset RA_DB_USER RA_DB_PASSWORD DJANGO_SETTINGS_MODULE
  R=$(mktemp -d)
  python3 -m venv "$R/venv"
  PY="$R/venv/bin/python"
  "$PY" -m pip install -r requirements.txt
  "$PY" -m pip check

  export RA_DB_SOCKET="$R/socket" RA_DB_PORT=55431
  mkdir "$RA_DB_SOCKET"
  initdb -D "$R/pg" --auth-local=peer --auth-host=reject --encoding=UTF8 --locale=C
  pg_ctl -D "$R/pg" -l "$R/db.log" -w \
    -o "-c listen_addresses='' -k '$RA_DB_SOCKET' -p $RA_DB_PORT" start
  trap 'pg_ctl -D "$R/pg" -m fast -w stop' EXIT
  createdb -h "$RA_DB_SOCKET" -p "$RA_DB_PORT" ra_backend
  check=$(psql -X -At -v ON_ERROR_STOP=1 -h "$RA_DB_SOCKET" -p "$RA_DB_PORT" \
    -d ra_backend -c "select current_database(), inet_server_addr() is null, current_setting('listen_addresses')=''")
  test "$check" = 'ra_backend|t|t'

  "$PY" manage.py check
  "$PY" manage.py makemigrations --check --dry-run
  "$PY" manage.py migrate --noinput
  "$PY" manage.py migrate --noinput
  "$PY" manage.py migrate --check
  "$PY" manage.py test -v 2
)
```

Первое применение создаёт таблицу, повтор не требует миграций. Django создаёт тестовую БД, применяет схему и удаляет её после тестов. Без явного абсолютного пути к сокету приложение не запускается. Ключ Django создаётся заново для каждого процесса. Этот режим рассчитан только на локальные проверки без сессий.

## Примеры контракта

[OpenAPI 3.1](openapi.json) и [тесты](catalog/tests.py) используют один набор ожидаемых JSON. Префикс `v1` выбирает версию API, `schemaVersion` задаёт форму ответа. Ревизии источников здесь не моделируются. Выдаются только UUID и название. Флаг `is_public` по умолчанию выключен и остаётся в БД.

| Запрос | Ожидаемый результат |
|---|---|
| GET /v1/catalog | 200, массив items в порядке UUID, возможен пустой массив |
| GET /v1/catalog/{id} | 200, объект item для открытого автодрома. ID задаётся UUID в нижнем регистре с дефисами |
| GET с закрытым или неизвестным UUID | Одинаковые 404 и not_found, без признака существования записи |
| HEAD | Статус соответствующего GET без тела |
| GET /v2/catalog | 400 и unsupported_version до обращения к каталогу |
| POST, PATCH, PUT, DELETE на обоих маршрутах | 405 и method_not_allowed, Allow содержит GET и HEAD, без обращения к БД |

## Локальный Docker Compose

[compose.yaml](compose.yaml) описывает одноразовую БД и запуск проверок. Во время выполнения у контейнеров нет сетевого подключения, они используют общий том сокета. Данные БД находятся в tmpfs. Образ приложения собирается из [Dockerfile](Dockerfile). Проверка конфигурации без сборки, вывода подставленных значений и запуска сервисов требует Docker Compose v2.

```sh
(
  set -eu
  RA_DB_PASSWORD=$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')
  export RA_DB_PASSWORD
  docker compose config --quiet
)
```
