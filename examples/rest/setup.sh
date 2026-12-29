#!/bin/sh
# Provision an independent, local-only Postgres cluster and local TLS identity.
set -eu
umask 077
cd "$(dirname "$0")"
root=$(pwd)
case "${1:-}" in
  "") state=$root/../../compiler/_build/m9 ;;
  test) state=$root/../../compiler/_build/m9-test ;;
  *) exit 2 ;;
esac
mkdir -p "$state"
cd "$state"
state=$(pwd -P)
chmod 700 .
if [ ! -f pg/PG_VERSION ]; then
  initdb -D pg -U ternlo_owner --auth-local=trust --auth-host=reject --encoding=UTF8 --locale=C >/dev/null
fi
if ! pg_ctl -D pg status >/dev/null; then
  pg_ctl -D pg -l "$state/postgres.log" -o "-c listen_addresses='' -c unix_socket_directories=$state -c unix_socket_permissions=0700 -p 55439" -w start
fi
export PGHOST="$state" PGPORT=55439 PGUSER=ternlo_owner PGDATABASE=postgres
if [ "$(psql -XAtc "SELECT count(*) FROM pg_roles WHERE rolname='ternlo_app'")" = 0 ]; then
  psql -X -v ON_ERROR_STOP=1 -c 'CREATE ROLE ternlo_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE; REVOKE CREATE ON SCHEMA public FROM PUBLIC; REVOKE TEMPORARY ON DATABASE postgres FROM PUBLIC;'
fi
python3 "$root/migrate.py"
for identity in writer reader other; do
  if [ ! -f "$identity.token" ]; then openssl rand -hex 32 > "$identity.token"; fi
  printf "Authorization: Bearer %s\\n" "$(cat "$identity.token")" > "$identity.header"
done
if [ ! -f identities.json ]; then
  cat > identities.json <<'EOF'
[
  {"name":"writer","tenant":1,"resources":[7,8,9],"permissions":["read","write","metrics"]},
  {"name":"reader","tenant":1,"resources":[7],"permissions":["read"]},
  {"name":"other","tenant":2,"resources":[7],"permissions":["read","write"]}
]
EOF
fi
if [ ! -f tls-v1 ] || [ ! -f server.pem ]; then
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout ca.key -out ca.pem -subj '/CN=Ternlo local test CA' -days 365 -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' -addext 'subjectKeyIdentifier=hash' 2>/dev/null
  openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout server.key -out server.csr -subj '/CN=localhost' 2>/dev/null
  printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid:always\n' > server.ext
  openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 90 -extfile server.ext -out server.pem
  touch tls-v1
fi
printf 'Private PostgreSQL cluster and TLS files ready in %s\n' "$state"
