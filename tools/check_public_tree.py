"""Check the Git index in an isolated export. Run from the repository root."""
import hashlib
import os
from pathlib import Path
import posixpath
import re
import subprocess
import tempfile

PRIVATE = re.compile(rb"-----BEGIN (?:[A-Z]+ )*PRIVATE KEY-----|/(?:Users|private/var/folders)/[^/]+/|github_pat_[a-zA-Z0-9_]{20,}|gh[pousr]_[A-Za-z0-9]{30,}")
EXCLUDED = {"_build", "node_modules", "deps", "__pycache__", ".ruff_cache", ".codex", ".agents"}
SUFFIXES = {".pem", ".key", ".p12", ".token", ".qcow2", ".raw", ".img", ".iso", ".pyc", ".vsix", ".beam", ".log"}


def check_path(name, content):
    p = Path(name)
    if (EXCLUDED.intersection(p.parts) or name.startswith("compiler/tmp/")
            or p.suffix.lower() in SUFFIXES or p.name.startswith(".env")
            or len(content) > 1048576 or PRIVATE.search(content)):
        raise ValueError(f"Review excluded path, size or private material in {name}")


def check_bundle(root, names):
    expected = {}
    for line in (root / "SHA256SUMS").read_text().splitlines():
        digest, name = line.split("  ", 1)
        if name in expected or not re.fullmatch("[0-9a-f]{64}", digest):
            raise ValueError("Invalid Temper manifest")
        expected[name] = digest
    if not {"METHOD.md", "LICENSE", "profiles/github.md", "profiles/strict-test-first.md"} <= expected.keys():
        raise ValueError("Missing required Temper files")
    if set(expected) | {"SHA256SUMS", "SOURCE.md"} != names:
        raise ValueError("Unexpected Temper inventory")
    for name, digest in expected.items():
        if hashlib.sha256((root / name).read_bytes()).hexdigest() != digest:
            raise ValueError(f"Temper checksum mismatch in {name}")


def check_links(name, content, names):
    for target in re.findall(r"\]\(([^)\s]+)\)", content):
        path = target.partition("#")[0]
        if not path or ":" in path:
            continue
        key = posixpath.normpath(posixpath.join(posixpath.dirname(name), path))
        if key not in names and not any(n.startswith(key + "/") for n in names):
            raise ValueError(f"Broken local link in {name} to {target}")


def main():
    raw = subprocess.check_output(["git", "ls-files", "-z"])
    names = {os.fsdecode(n) for n in raw.split(b"\0") if n}
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()
        subprocess.run(["git", "checkout-index", "--all", f"--prefix={root}/"], check=True)
        for name in sorted(names):
            p = root / name
            if p.is_symlink():
                target = os.readlink(p)
                if (not name.startswith(("examples/monitor/src/", "examples/service/src/"))
                        or os.path.isabs(target) or not p.resolve().is_relative_to(root / "examples")
                        or not p.is_file()):
                    raise ValueError(f"Unexpected link {name}")
            data = p.read_bytes()
            check_path(name, data)
            if name.endswith(".md"):
                check_links(name, data.decode(), names)
        check_bundle(root / ".agent-temper", {n.split("/", 1)[1] for n in names if n.startswith(".agent-temper/")})
    print(f"Verified {len(names)} indexed paths, local Markdown file links and Temper inventory")


if __name__ == "__main__":
    main()
