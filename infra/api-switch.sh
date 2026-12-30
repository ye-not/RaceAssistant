#!/bin/bash
# Change only the proxy in the existing Compose project. Run as root on the VPS.
set -euo pipefail
umask 077
action=${1:?open or close}
case "$action" in open|close) ;; *) exit 2 ;; esac
: "${STATE:?}" "${DOMAIN:?}" "${CODE:?}" "${PUBLIC_IPV4:?}"
[[ $STATE =~ ^/srv/[a-z0-9-]+$ && $DOMAIN =~ ^[a-z0-9.-]+$ ]]
dir=$(cd "$(dirname "$0")" && pwd)
cd "$CODE"
export BIND=127.0.0.1 API_CONFIG="$dir/nginx.conf"
project=${STATE##*/}
exec 8>/run/ra-tls-004.lock
flock -w 60 8
exec 9>"/run/$project.lock"
flock -w 60 9
[[ $(cat "$STATE/conf/domain") == "$DOMAIN" ]]
[[ $(cat "$STATE/running") == "$(git rev-parse HEAD)" ]]
[[ -z $(git status --porcelain) ]]
base=(docker compose --env-file /dev/null -p "$project" -f infra/compose.yaml)
public=("${base[@]}" -f "$dir/compose.api.yaml")
replace=(up -d --no-deps --force-recreate --pull never --wait --wait-timeout 60 proxy)
private_check() {
    [[ $("${base[@]}" port proxy 8443) == 127.0.0.1:443 ]] || return 1
    curl -fsS --noproxy '*' --max-time 10 --resolve "editor.$DOMAIN:443:127.0.0.1" \
        "https://editor.$DOMAIN/editor/login/" | grep csrfmiddlewaretoken >/dev/null || return 1
}
close_api() {
    echo 'Restoring loopback-only proxy'
    "${base[@]}" "${replace[@]}" || return 1
    [[ $(docker port "$("${base[@]}" ps -q proxy)") == '8443/tcp -> 127.0.0.1:443' ]] || return 1
    private_check || return 1
    echo 'PASS: private only'
}
if [[ $action == close ]]; then close_api; exit; fi
private_check
[[ $(docker port "$("${base[@]}" ps -q proxy)") == '8443/tcp -> 127.0.0.1:443' ]]
[[ -z $(ss -Hlnt 'sport = :5432') ]]
[[ $(docker inspect -f '{{.HostConfig.NetworkMode}}' "$("${base[@]}" ps -q db)") == none ]]
[[ -z $(docker port "$("${base[@]}" ps -q app)") ]]
systemctl is-active --quiet ra-tls-004.timer
LC_ALL=C ufw status | grep '^Status: active' >/dev/null
ip -4 -o addr show | grep -F " $PUBLIC_IPV4/" >/dev/null
python3 -c 'import ipaddress,sys;sys.exit(not ipaddress.IPv4Address(sys.argv[1]).is_global)' "$PUBLIC_IPV4"
sed "s/@DOMAIN@/$DOMAIN/g" "$dir/nginx.conf.in" > "$API_CONFIG.new"
chmod 644 "$API_CONFIG.new"
mv "$API_CONFIG.new" "$API_CONFIG"
"${public[@]}" config --format json | python3 -c '
import json,os,sys
p=json.load(sys.stdin)["services"]["proxy"]
ports=[(x["host_ip"],str(x["published"]),x["target"],x["protocol"]) for x in p["ports"]]
if sorted(ports)!=sorted([("127.0.0.1","443",8443,"tcp"),(os.environ["PUBLIC_IPV4"],"443",9443,"tcp")]): sys.exit("unsafe ports")
if [x["source"] for x in p["volumes"] if x["target"]=="/etc/nginx/nginx.conf" and x["read_only"]]!=[os.environ["API_CONFIG"]]: sys.exit("wrong config")
'
"${public[@]}" run --rm --no-deps -T --entrypoint nginx proxy -t
rollback() {
    trap - EXIT HUP INT TERM
    if ! close_api; then
        echo 'Rollback failed, stopping proxy' >&2
        "${base[@]}" stop proxy || true
    fi
    exit 1
}
trap rollback EXIT
trap 'exit 1' HUP INT TERM
"${public[@]}" "${replace[@]}"
private_check
[[ $("${public[@]}" port proxy 9443) == "$PUBLIC_IPV4:443" ]]
python3 "$dir/api-check.py" "$DOMAIN" "$PUBLIC_IPV4"
trap - EXIT HUP INT TERM
echo 'PASS: HTTPS API open, editor on loopback only'
