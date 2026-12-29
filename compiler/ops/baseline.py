"""Reconstruct the M11 application for side-by-side deployment with the M12 runtime."""
from pathlib import Path
import shutil
import subprocess
import fleet as f

root = f.SOURCES["blue"]
original = f.SOURCES["green"]
if root.exists():
    raise SystemExit("Baseline already staged")
root.mkdir(parents=True)
for folder in ["sql", "src", "packages"]:
    shutil.copytree(original / folder, root / folder)
shutil.copyfile(original / "web.json", root / "web.json")
(root / "ternlo.json").write_text((original / "ternlo.json").read_text().replace(
    '"version": "1.1.0"', '"version": "1.0.0"'))
(root / "sql/queries/latest.sql").unlink()
app = root / "src/app.ternlo"
app.write_text(app.read_text().replace("sql.latest(repo, d)?", "sql.history(repo, d)?"))
subprocess.run([f.BASE/"bin/ternlo", "pkg", "resolve", root], check=True)
subprocess.run([f.BASE/"bin/ternlo", "pkg", "approve", root,
                "61a5bfd816e796b6e28e0bca288614dee73baf8dc1306977d9b20915aee7d6c9"], check=True)
