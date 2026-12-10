#!/usr/bin/env python3
"""Build the status line bundles into dist/<date>/.

Packages files from bundles/ (shared, macos, windows) into
dist/<date>/claude-code-statusline-<os>.zip, where <date> is the newest entry
of that bundle's CHANGELOG.md. Fails if any file under bundles/ is left out.
Each zip also gets build.json, whose id is a hash of every other file in the
zip: the installer keeps it, so the claude-code-statusline-update skill can
tell a release from what is installed, a same-day re-release included.

    python3 build.py
"""
import hashlib
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import NoReturn

ROOT = Path(__file__).resolve().parent


def entries(base, *paths, mode=0o644):
    return [(p, f"{base}/{p}", mode) for p in paths]


SHARED = entries(
    "bundles/shared",
    "FEEDBACK.md",
    "theme/dark-ansi-gray.json",
    "skill/claude-code-statusline-update/SKILL.md",
)

BUNDLES = {
    "macos": SHARED + entries(
        "bundles/macos",
        "README.md",
        "CHANGELOG.md",
        "HANDOFF.md",
        "statusline.swift",
        "install.py",
        "skill/claude-code-statusline-update/fetch.py",
    ) + entries("bundles/macos", "statusline.test.sh", "install.sh",
                "skill/claude-code-statusline-update/fetch.test.py", mode=0o755),
    "windows": SHARED + entries(
        "bundles/windows",
        "README.md",
        "CHANGELOG.md",
        "HANDOFF.md",
        "statusline.cs",
        "statusline.test.ps1",
        "install.ps1",
        "skill/claude-code-statusline-update/fetch.ps1",
        "skill/claude-code-statusline-update/fetch.test.ps1",
    ),
}


def build_id(stage):
    """Hash of every file staged so far, by path and content: equal for equal zips."""
    h = hashlib.sha256()
    for f in sorted(p for p in stage.rglob("*") if p.is_file()):
        h.update(f.relative_to(stage).as_posix().encode() + b"\0")
        h.update(hashlib.sha256(f.read_bytes()).digest())
    return h.hexdigest()


def die(msg) -> NoReturn:
    sys.exit(f"build.py: {msg}")


def newest_date(changelog):
    m = re.search(r"^## (\d{4}-\d{2}-\d{2})$", changelog.read_text(), re.M)
    if not m:
        die(f"{changelog} has no '## YYYY-MM-DD' entry")
    return m.group(1)


def main():
    used = set()
    for name, files in BUNDLES.items():
        date = newest_date(ROOT / "bundles" / name / "CHANGELOG.md")
        top = f"claude-code-statusline-{name}"
        out_dir = ROOT / "dist" / date
        out_dir.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory() as t:
            stage = Path(t) / top
            for dest, src_rel, mode in files:
                src = ROOT / src_rel
                if not src.is_file():
                    die(f"missing source file: {src_rel}")
                used.add(src_rel)
                f = stage / dest
                f.parent.mkdir(parents=True, exist_ok=True)
                f.write_bytes(src.read_bytes())
                f.chmod(mode)
            build = stage / "build.json"
            build.write_text(json.dumps({"id": build_id(stage)}) + "\n")
            build.chmod(0o644)
            zip_path = out_dir / f"{top}.zip"
            zip_path.unlink(missing_ok=True)
            if subprocess.run(["zip", "-rqX", str(zip_path), top], cwd=t).returncode != 0:
                die(f"zip failed for {top}")
        print(f"{zip_path.relative_to(ROOT)}  ({len(files)} files)")

    unused = sorted(str(p.relative_to(ROOT)) for p in (ROOT / "bundles").rglob("*")
                    if p.is_file() and p.name != ".DS_Store" and str(p.relative_to(ROOT)) not in used)
    if unused:
        die("files under bundles/ that no bundle includes: " + ", ".join(unused))


if __name__ == "__main__":
    main()
