#!/bin/bash
# Test a candidate template without touching the running proxy or its files.
set -euo pipefail
umask 077
: "${STATE:?}" "${DOMAIN:?}"
[[ $STATE =~ ^/srv/[a-z0-9-]+$ && $DOMAIN =~ ^[a-z0-9.-]+$ ]] || { echo "Guard failed at line $LINENO" >&2; exit 1; }
[[ $(cat "$STATE/conf/domain") == "$DOMAIN" ]] || { echo "Guard failed at line $LINENO" >&2; exit 1; }
export BIND=127.0.0.1
cd "$(dirname "$0")/.."
project=${STATE##*/}
exec 9>"/run/$project.lock"
flock -w 30 9
tmp=$(mktemp -d "$STATE/preview.XXXXXXXX")
export PREVIEW_CONFIG=$tmp/nginx.conf
dc=(docker compose --env-file /dev/null -p "$project" -f infra/compose.yaml -f infra/compose.preview.yaml)
cid=
cleanup() {
    if [[ -n $cid ]]; then docker stop -t 5 "$cid" >/dev/null || return 1; fi
    unlink "$PREVIEW_CONFIG"
    rmdir "$tmp"
}
trap cleanup EXIT
sed "s/@DOMAIN@/$DOMAIN/g" infra/nginx.conf.in > "$PREVIEW_CONFIG"
chmod 644 "$PREVIEW_CONFIG"
[[ $("${dc[@]}" port proxy 8443) == 127.0.0.1:443 ]] || { echo "Guard failed at line $LINENO" >&2; exit 1; }
cid=$("${dc[@]}" run -d --rm --no-deps -p 127.0.0.1:19443:9443 proxy)
[[ $(docker port "$cid") == '9443/tcp -> 127.0.0.1:19443' ]] || { echo "Guard failed at line $LINENO" >&2; exit 1; }
docker exec "$cid" nginx -t
api=api.$DOMAIN
editor=editor.$DOMAIN
request=(curl --noproxy '*' -sS --max-time 10 --connect-to "$api:443:127.0.0.1:19443")
"${request[@]}" -f "https://$api/v1/catalog" | python3 -c 'import json,sys; sys.exit(json.load(sys.stdin)["schemaVersion"] != 1)'
python3 infra/feeds.py "$DOMAIN" 127.0.0.1 19443
[[ $("${request[@]}" -o /dev/null -w '%{http_code}' "https://$api/editor/login/") == 404 ]] || { echo "Guard failed at line $LINENO" >&2; exit 1; }
[[ $("${request[@]}" -o /dev/null -w '%{http_code}' -X POST "https://$api/v1/catalog") == 405 ]] || { echo "Guard failed at line $LINENO" >&2; exit 1; }
rc=0
curl --noproxy '*' -s --max-time 10 --connect-to "$editor:443:127.0.0.1:19443" "https://$editor/editor/login/" -o /dev/null || rc=$?
[[ $rc == 35 ]] || { echo "Guard failed at line $LINENO" >&2; exit 1; }
curl --noproxy '*' -fsS --max-time 10 --resolve "$editor:443:127.0.0.1" "https://$editor/editor/login/" | grep csrfmiddlewaretoken >/dev/null
cleanup
trap - EXIT
echo 'PASS: preview removed, API isolated, private editor reachable'
