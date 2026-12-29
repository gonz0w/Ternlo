"""Apply trusted migrations to the operator-selected cluster, one transaction per file."""
from pathlib import Path
import hashlib
import re
import subprocess


def run(sql):
    return subprocess.check_output(["psql", "-XAtq", "-v", "ON_ERROR_STOP=1"],
                                   text=True, input=sql).strip()


root = Path(__file__).resolve().parent / "sql/migrations"
run("CREATE TABLE IF NOT EXISTS public.ternlo_migrations "
    "(name text PRIMARY KEY, digest text NOT NULL);")
rows = run("SELECT name,digest FROM public.ternlo_migrations ORDER BY name;")
applied = [tuple(r.split("|")) for r in rows.splitlines()]
files = []
for i, path in enumerate(sorted(root.glob("*.sql")), 1):
    if not re.fullmatch(f"{i:03d}_[a-z0-9_]+.sql".replace(".", r"\."), path.name):
        raise SystemExit("Expected sequential migration filenames")
    data = path.read_bytes()
    files.append((path.name, hashlib.sha256(data).hexdigest(), data.decode()))
if applied != [(n, h) for n, h, _ in files[:len(applied)]]:
    raise SystemExit("Applied migration changed or missing")
for name, digest, sql in files[len(applied):]:
    run("BEGIN;\nLOCK TABLE public.ternlo_migrations IN EXCLUSIVE MODE;\n"
        + sql + f"\nINSERT INTO public.ternlo_migrations VALUES ('{name}','{digest}');\nCOMMIT;")
    print("Applied", name)
