#!/bin/sh
# From compiler/. Repeating these writes is safe for the provisioned fixture.
set -eu
base=https://127.0.0.1:19443/sensors
request() {
    curl -fsS --cacert _build/m9/ca.pem -H @_build/m9/writer.header "$@"
}
put() {
    request -X PUT -H 'Content-Type: application/json' \
        -d "{\"sequence\":$2,\"tenths\":$3}" "$base/$1/readings/$2" -w ' HTTP %{http_code}\n'
}
put 7 41 285
put 7 42 310
put 8 42 215
put 9 42 340
for sensor in 7 8 9; do
    request "$base/$sensor/latest" -w '\n'
done
