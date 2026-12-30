#!/bin/bash
# Keep the real TLS hostname and HTTPS origin in an isolated Chrome session.
set -euo pipefail
umask 077
host=${1:?SSH alias}
domain=${2:?base domain}
config=${3:?SSH config}
[[ $domain =~ ^[a-z0-9.-]+$ && $host =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "Guard failed at line $LINENO" >&2; exit 1; }
chrome='/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
[[ -x $chrome && -f $config ]] || { echo "Guard failed at line $LINENO" >&2; exit 1; }
work=$(mktemp -d /tmp/ra-editor.XXXXXXXX)
sshargs=(-F "$config" -S "$work/control")
cleanup() {
    if [[ -S $work/control ]]; then
        ssh "${sshargs[@]}" -O exit "$host" || true
    fi
    # Only the disposable browser profile created in this invocation.
    python3 -I -c 'import shutil,sys; shutil.rmtree(sys.argv[1])' "$work"
}
trap cleanup EXIT
for n in 1 2 3 4 5; do
    echo "SSH $n/5"
    : > "$work/log"
    if ssh "${sshargs[@]}" -v -E "$work/log" -M -fNT -o ExitOnForwardFailure=yes \
        -L 127.0.0.1:18443:127.0.0.1:443 "$host"; then break; fi
    tail -4 "$work/log"
    if grep -Eq 'Remote protocol version|Authenticated to|Host key verification' "$work/log" ||
       ! grep -Eq 'Connection closed by|Connection reset by|timed out during banner exchange' "$work/log"; then exit 1; fi
    sleep 5
done
ssh "${sshargs[@]}" -O check "$host"
if [[ -n ${4:-} ]]; then
    ssh "${sshargs[@]}" -t "$host" "$4"
fi
url="https://editor.$domain/editor/login/"
curl -fsS --noproxy '*' --connect-to "editor.$domain:443:127.0.0.1:18443" --max-time 10 "$url" |
    grep csrfmiddlewaretoken >/dev/null
echo 'HTTPS OK. Quit the separate Chrome instance to close the tunnel.'
"$chrome" --user-data-dir="$work/profile" --no-first-run --no-default-browser-check \
    --no-proxy-server --disable-quic --incognito \
    --host-resolver-rules="MAP editor.$domain:443 127.0.0.1:18443" "$url"
