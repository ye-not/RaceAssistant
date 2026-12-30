#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/../backend"
unset PGHOST PGHOSTADDR PGPORT PGDATABASE PGUSER PGPASSWORD PGSERVICE PGSERVICEFILE PGOPTIONS
unset DJANGO_SETTINGS_MODULE RA_DB_NAME RA_DB_USER RA_DB_PASSWORD RA_LOCAL_DEBUG
root=$(mktemp -d /tmp/ra-drill.XXXXXXXX)
echo "$root"
export EXPECTED=$root/reference RA_DB_PORT=55431
export DRILL_PASSWORD=$(openssl rand -hex 32)
revision=$(git rev-parse HEAD)
cluster() {
    export RA_DB_SOCKET=$root/$1
    mkdir "$RA_DB_SOCKET"
    initdb -D "$RA_DB_SOCKET/data" --auth-local=peer --auth-host=reject --encoding=UTF8 --locale=C >/dev/null
    pg_ctl -D "$RA_DB_SOCKET/data" -l "$RA_DB_SOCKET/log" -o "-h '' -k $RA_DB_SOCKET -p $RA_DB_PORT" -w start
    trap 'pg_ctl -D "$RA_DB_SOCKET/data" -m fast -w stop' EXIT
    export PGHOST=$RA_DB_SOCKET PGPORT=$RA_DB_PORT
    createdb ra_backend
}
fixture() { python manage.py shell -c "exec(open('../infra/fixture.py').read())"; }
cluster a
python manage.py migrate --noinput >/dev/null
python manage.py migrate --check
python manage.py makemigrations --dry-run --check
python manage.py test
mkdir "$root/source" "$root/source/conf" "$root/source/media"
openssl rand -hex 48 >"$root/source/conf/app-key"
openssl rand -hex 32 >"$root/source/conf/db-key"
echo example.org >"$root/source/conf/domain"
echo synthetic >"$root/source/media/sample"
export RA_DOMAIN=example.org RA_KEY_FILE=$root/source/conf/app-key
python manage.py check --deploy --fail-level WARNING --settings=config.production
fixture
python - "$root" <<'PY'
from pathlib import Path
from pyrage.x25519 import Identity
import sys
root = Path(sys.argv[1])
key = Identity.generate()
(root / "identity").write_text(str(key))
(root / "source/conf/recipient").write_text(str(key.to_public()))
PY
pg_dump -Fc -d ra_backend >"$root/dump"
pg_restore -f /dev/null <"$root/dump"
sum=$(python ../infra/archive.py pack "$root/source" "$root/copy.age" "$revision" <"$root/dump")
ssh-keygen -q -t ed25519 -N "" -f "$root/sign"
echo "ra $(cat "$root/sign.pub")" >"$root/trusted"
echo "$sum  copy.age" >"$root/checksum"
ssh-keygen -Y sign -f "$root/sign" -n ra-backup "$root/checksum"
ssh-keygen -Y verify -f "$root/trusted" -I ra -n ra-backup -s "$root/checksum.sig" <"$root/checksum"
pg_ctl -D "$RA_DB_SOCKET/data" -m fast -w stop
trap - EXIT
mkdir "$root/lost"
mv "$root"/{a,source,dump} "$root/lost/"
cluster b
unpack() { python ../infra/archive.py unpack "$1" "$2" "$revision" "$root/identity" "$sum"; }
head -c 100 "$root/copy.age" >"$root/broken"
if unpack "$root/fail" "$root/broken" 2>"$root/error"; then exit 1; fi
grep -q 'Invalid archive checksum' "$root/error"
unpack "$root/new" "$root/copy.age"
if unpack "$root/new" "$root/copy.age" 2>"$root/error"; then exit 1; fi
grep -q FileExistsError "$root/error"
psql -X -v ON_ERROR_STOP=1 -d ra_backend -c "CREATE ROLE nobody LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE" -c "ALTER DATABASE ra_backend OWNER TO nobody"
pg_restore -1 --no-owner --no-acl --role=nobody -d ra_backend <"$root/new/db.dump"
export PGOPTIONS="-c role=nobody"
export RA_KEY_FILE=$root/new/conf/app-key
python manage.py migrate --check
grep -qx synthetic "$root/new/media/sample"
fixture
export DJANGO_SETTINGS_MODULE=config.production
gunicorn --no-control-socket --bind "unix:$root/app.sock" --workers 2 config.wsgi:application >"$root/app.log" 2>&1 &
worker=$!
trap 'kill "$worker" || true; wait "$worker" || true; pg_ctl -D "$RA_DB_SOCKET/data" -m fast -w stop' EXIT
for i in {1..50}; do [[ ! -S "$root/app.sock" ]] || break; sleep .1; done
probe() {
    code=$(curl -sS --max-time 8 --unix-socket "$root/app.sock" -H "X-Forwarded-Proto: https" \
        -o "$root/body" -w '%{http_code}' "http://$1$2")
    echo "$1 $2 $code"
    [[ $code == "$3" ]]
}
probe api.example.org /v1/catalog 200
probe api.example.org /v1/links 200
probe api.example.org /v1/updates 200
probe api.example.org /v2/schedules 200
probe api.example.org /editor/ 404
probe editor.example.org /v1/catalog 404
probe editor.example.org /editor/login/ 200
probe untrusted.invalid /editor/ 400
pg_ctl -D "$RA_DB_SOCKET/data" -m fast -w stop
probe api.example.org /v1/catalog 500
pg_ctl -D "$RA_DB_SOCKET/data" -l "$RA_DB_SOCKET/log" -o "-h '' -k $RA_DB_SOCKET -p $RA_DB_PORT" -w start
probe api.example.org /v1/catalog 200
