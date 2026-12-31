#!/bin/sh
# Clean build directories are necessary to detect extra files and compare inventories.
set -eu
cd "$(dirname "$0")/.."
mkdir -p _build/m12
out=$(mktemp -d "$PWD/_build/m12/ci.XXXXXX")
root=../examples/rest-packages
mix format --check-formatted
python3 -B ops/hosts/test_maintenance.py
python3 -B ops/hosts/test_cold_start.py
python3 -B ops/hosts/test_discovery_check.py
python3 -B ops/hosts/saga_check.py
python3 -B ops/hosts/test_warehouse_check.py
python3 -B ops/hosts/warehouse_check.py
python3 -B ops/scorecard/test_score.py
python3 -B ops/scorecard/test_campaign.py
python3 -B ops/scorecard/campaign.py
python3 -B ops/scorecard/test_holdout.py
python3 -B ops/scorecard/holdout.py
python3 -B ops/scorecard/test_drift.py
python3 -B ops/scorecard/drift.py
python3 -B ops/scorecard/test_final.py
python3 -B ops/scorecard/test_final_report.py
python3 -B ops/scorecard/test_reducer.py
python3 -B ops/scorecard/test_compile_cost.py
python3 -B test/tools/launcher.py
python3 -B ops/scorecard/final.py
mix compile --warnings-as-errors
if [ -n "${TERNLO_WORKER_IMAGE:-}" ]; then
  mix test --warnings-as-errors --include mailbox_pg --include linux_worker
else
  mix test --warnings-as-errors --include mailbox_pg
fi
bin/ternlo format --check "$root"
TERNLO_APPROVED_LOCK="${M12_LOCK:-39f516ad6d38519a7caff95f17ee2de3b4f2a757f9b07e7ccb4ed1e78c5bd3a7}" bin/ternlo pkg audit "$root"
bin/ternlo test "$root"
bin/ternlo build --jobs 4 --cache "$out/cache" --out "$out/beam" "$root"
bin/ternlo build --jobs 4 --cache "$out/cache" --out "$out/warm" "$root"
diff -r "$out/beam" "$out/warm"
bin/ternlo verify "$root" "$out/beam"
bin/ternlo release "$root" "$out/release"
bin/ternlo release "$root" "$out/rebuilt"
cmp "$out/release/SHA256SUMS" "$out/rebuilt/SHA256SUMS"
bin/ternlo release --verify "$root" "$out/release"
cmp "$root/ternlo.lock" "$out/release/ebin/packages.lock"
python3 test/tools/lsp.py --packages
python3 test/tools/registry.py
echo "Verified CI output $out"
