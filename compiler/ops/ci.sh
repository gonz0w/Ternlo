#!/bin/sh
# Clean build directories are necessary to detect extra files and compare inventories.
set -eu
cd "$(dirname "$0")/.."
# Only the fresh comparison directory belongs to this invocation.
scratch() {
  python3 -B - "$@" <<'PYTHON'
import os, shutil, stat, sys, tempfile
from pathlib import Path

parent = Path.cwd() / "_build/m12"
for path in (parent.parent, parent):
    if len(sys.argv) == 1:
        path.mkdir(exist_ok=True)
    if not stat.S_ISDIR(path.lstat().st_mode):
        raise SystemExit("Refusing redirected CI scratch")
if len(sys.argv) == 1:
    path = Path(tempfile.mkdtemp(prefix="ci.", dir=parent))
    info = path.lstat()
    print(f"{info.st_dev}:{info.st_ino}:{path}")
else:
    device, inode, name = sys.argv[1].split(":", 2)
    path = Path(name)
    info = path.lstat()
    if (path.parent != parent or not path.name.startswith("ci.")
            or not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
            or (info.st_dev, info.st_ino) != (int(device), int(inode))
            or os.path.lexists(path / ".hold") or not shutil.rmtree.avoids_symlink_attacks):
        raise SystemExit(f"Review held or changed CI scratch: {path}")
    shutil.rmtree(path)
PYTHON
}
finish() {
  status=$?
  trap - EXIT
  trap '' HUP INT TERM
  if ! scratch "$identity"; then
    [ "$status" -ne 0 ] || status=1
  fi
  exit "$status"
}
identity=$(scratch)
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
out=${identity#*:*:}
root=../examples/rest-packages
mix format --check-formatted
python3 -B ops/hosts/test_maintenance.py
python3 -B ops/hosts/test_cold_start.py
python3 -B -W error ops/hosts/test_review_worker.py
python3 -B -W error ops/hosts/test_offline_supervisor.py
python3 -B ops/hosts/test_discovery_check.py
python3 -B ops/hosts/saga_check.py
python3 -B ops/hosts/test_warehouse_check.py
python3 -B ops/hosts/warehouse_check.py
python3 -B ops/self_hosting/test_bootstrap.py
python3 -B ops/self_hosting/test_integration.py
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
python3 -B ops/scorecard/test_fast_build.py
python3 -B ops/scorecard/test_session.py
python3 -B ops/scorecard/test_worker_cost.py
python3 -B ops/scorecard/test_resident.py
python3 -B ops/scorecard/test_resident_profile.py
python3 -B ops/scorecard/test_fresh_profile.py
python3 -B ops/scorecard/test_fresh_cost.py
python3 -B ops/scorecard/test_snapshot_cost.py
python3 -B ops/scorecard/test_sensor_profile.py
python3 -B ops/scorecard/test_resident_drivers.py
python3 -B ops/scorecard/test_build_phases.py
python3 -B ops/scorecard/build_phases.py
python3 -B test/tools/bootstrap_lexer.py
python3 -B test/tools/bootstrap_frontend.py
python3 -B test/tools/launcher.py
python3 -B test/tools/fast_launcher.py
bin/ternlo-fast prepare
python3 -B test/tools/mcp.py
python3 -B test/tools/freshness.py
python3 -B test/tools/session.py
python3 -B test/tools/worker_session.py
python3 -B test/tools/snapshot_session.py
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
bin/ternlo build --frontend ternlo --cache "$out/frontend-cache" --out "$out/frontend" "$root"
bin/ternlo build --frontend ternlo --cache "$out/frontend-cache" --out "$out/frontend-warm" "$root"
diff -r "$out/beam" "$out/frontend"
diff -r "$out/frontend" "$out/frontend-warm"
bin/ternlo verify "$root" "$out/beam"
bin/ternlo release "$root" "$out/release"
bin/ternlo release "$root" "$out/rebuilt"
cmp "$out/release/SHA256SUMS" "$out/rebuilt/SHA256SUMS"
bin/ternlo release --verify "$root" "$out/release"
cmp "$root/ternlo.lock" "$out/release/ebin/packages.lock"
python3 test/tools/lsp.py --packages
python3 test/tools/lsp.py --packages --frontend
python3 test/tools/registry.py
echo "Verified CI output"
