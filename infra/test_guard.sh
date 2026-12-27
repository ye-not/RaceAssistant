#!/bin/bash
# Fault injection in a disposable copy. No host paths or Docker daemon required.
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d /tmp/ra-guard.XXXXXXXX)
export STATE=$tmp/test
mkdir -p "$STATE/conf" "$tmp/infra" "$tmp/bin"
echo example.org >"$STATE/conf/domain"
cp archive.py nginx.conf.in "$tmp/infra/"
sed -e 's|\^/srv/|^'"$tmp"'/|' -e 's|/run/|'"$tmp"'/|' \
    -e 's|/opt/ra-tools/bin/python|python|' -e 's|/etc/|'"$tmp"'/keys/|' ra >"$tmp/infra/ra"
cd "$tmp"
export PATH=$tmp/bin:$PATH
printf '#!/bin/sh\nexit 0\n' >bin/flock
cat >bin/docker <<'SH'
#!/bin/sh
echo "$*" >>"$STATE/commands"
case "$*" in
    *"migrate --noinput"*) exit 12 ;;
    *pg_dump*) echo partial; exit 13 ;;
    *pg_restore*) cat >"$STATE/observed" ;;
esac
SH
for name in chown timeout; do cp bin/flock "bin/$name"; done
chmod +x bin/*
git init -q
git add infra bin
git -c user.name=local -c user.email=local@example.invalid commit -qm test
printf "/test/\n/keys/\n/recovery/\n/identity\n" >>.git/info/exclude
git rev-parse HEAD >"$STATE/running"
bash infra/ra backup && exit 1 || [[ $? == 13 ]]
[[ ! -e $STATE/pending.dump ]]
grep -q 'up -d --wait app proxy' "$STATE/commands"
bash infra/ra start && exit 1 || [[ $? == 12 ]]
[[ -e $STATE/incomplete ]]
tail -1 "$STATE/commands" | grep -q 'stop proxy app'
before=$(wc -l <"$STATE/commands")
if bash infra/ra start; then exit 1; fi
if bash infra/ra backup; then exit 1; fi
[[ $(wc -l <"$STATE/commands") == "$before" ]]
echo "PASS migration and dump failure guards"
mkdir -p keys/test keys/recovery test/media test/backups
openssl rand -hex 48 >test/conf/app-key
openssl rand -hex 32 >test/conf/db-key
python - <<'PY'
from pathlib import Path
from pyrage.x25519 import Identity
key = Identity.generate()
Path("identity").write_text(str(key))
Path("test/conf/recipient").write_text(str(key.to_public()))
PY
ssh-keygen -q -t ed25519 -N '' -f keys/test/sign
echo "ra $(cat keys/test/sign.pub)" >keys/recovery/trusted
# Start another simulation with a healthy dump and a failed migration.
unlink test/incomplete
sed 's/echo partial; exit 13/echo synthetic/' bin/docker >bin/healthy
mv bin/healthy bin/docker
chmod +x bin/docker infra/ra
git add bin/docker infra/ra
git -c user.name=local -c user.email=local@example.invalid commit -qm simulation
git rev-parse HEAD >test/running
export REMOTE=simulated
bash infra/ra update "$tmp" && exit 1 || [[ $? == 12 ]]
[[ -e test/incomplete ]]
export STATE=$tmp/recovery
file=$(echo test/backups/*.age)
cp "$file.sha256" test/good
echo altered >"$file.sha256"
if bash infra/ra restore "$file" identity; then exit 1; fi
[[ ! -e recovery ]]
cp test/good "$file.sha256"
bash infra/ra restore "$file" identity
cmp test/running recovery/running
cmp test/conf/app-key recovery/conf/app-key
grep -qx synthetic recovery/observed
[[ ! -e recovery/incomplete && ! -e recovery/db.dump ]]
echo "PASS signed backup, tamper rejection and isolated rollback with simulated services"
