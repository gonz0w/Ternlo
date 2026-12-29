#!/bin/sh
set -eu
umask 077
mkdir -p /tmp/run
cd /tmp/run
# Only the operator supplies this tar on standard input. It stays on tmpfs.
tar -xf -
chmod 700 secrets
chmod 600 secrets/*
ln -s /socket/.s.PGSQL.55439 .s.PGSQL.55439
erl +S 4:4 -noshell -noinput -pa /srv/ebin -eval 'ternlo_web:start().' -extra deploy /tmp/run 19453 &
server=$!
trap 'touch "drain.$server"; wait "$server"; exit $?' TERM INT
wait "$server"
