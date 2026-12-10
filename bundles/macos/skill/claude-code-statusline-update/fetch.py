"""Finds the latest claude-code-statusline release for macOS and tells whether it differs from
the install.

Prints INSTALLED, RELEASE and TEMP lines as it learns them, then one result line:
CURRENT (nothing to install, the download removed), NEW <bundle folder> (exit 0), or FAILED
(exit 1, nothing installed). SKILL.md beside this file says what to do with each.
"""
import hashlib
import io
import json
import os
import re
import shutil
import sys
import tempfile
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

# The tests point this at a local server.
API = os.environ.get("CLAUDE_STATUSLINE_UPDATE_API",
                     "https://api.github.com/repos/shyo21/claude-code-statusline/releases/latest")
TOP = "claude-code-statusline-macos"
# What the installer leaves beside the program: the bundle's CHANGELOG.md and build.json.
PROG_DIR = Path.home() / ".claude" / "statusline"
DATE = re.compile(r"\d{4}-\d{2}-\d{2}")
DATE_LINE = re.compile(r"^## (\d{4}-\d{2}-\d{2})$", re.M)


class Failed(Exception):
    pass


def get(url, accept):
    req = urllib.request.Request(url, headers={"Accept": accept, "User-Agent": "claude-code-statusline-update"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.read()
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", "replace")[:300]
        raise Failed(f"GitHub answered {e.code} for {url}: {body}")
    except (urllib.error.URLError, OSError) as e:
        raise Failed(f"could not reach {url}: {getattr(e, 'reason', e)}")


def installed():
    changelog, record = PROG_DIR / "CHANGELOG.md", PROG_DIR / "build.json"
    if not changelog.exists():
        raise Failed(f"no {changelog}: the status line was not installed here by its installer. "
                     "Install it from the release zip by hand (its HANDOFF.md)")
    dates = DATE_LINE.findall(changelog.read_text())
    if not dates:
        raise Failed(f"{changelog} names no bundle date; show it to the person")
    if not record.exists():
        raise Failed(f"no {record}: the install came from a repository checkout or a bundle from "
                     "before the update skill, so what is installed cannot be compared with a release. "
                     "Install the latest release zip by hand (its HANDOFF.md)")
    try:
        build = json.loads(record.read_text()).get("id")
    except (json.JSONDecodeError, AttributeError) as e:
        raise Failed(f"{record} is not a build record ({e}); show it to the person")
    if not isinstance(build, str):
        raise Failed(f"{record} names no build id; show it to the person")
    return dates[0], build


def release():
    try:
        rel = json.loads(get(API, "application/vnd.github+json"))
    except json.JSONDecodeError as e:
        raise Failed(f"GitHub's answer for {API} is not JSON ({e})")
    tag = rel.get("tag_name") if isinstance(rel, dict) else None
    if not (isinstance(tag, str) and DATE.fullmatch(tag)):
        raise Failed(f"the latest release's tag {tag!r} is not a date")
    for a in rel.get("assets") or []:
        if a.get("name") == f"{TOP}.zip":
            digest = a.get("digest") or ""
            if not digest.startswith("sha256:"):
                raise Failed(f"GitHub gave no SHA-256 for {TOP}.zip of release {tag}")
            url = a.get("browser_download_url")
            if not isinstance(url, str):
                raise Failed(f"GitHub gave no download address for {TOP}.zip of release {tag}")
            return tag, url, digest.removeprefix("sha256:")
    raise Failed(f"release {tag} has no {TOP}.zip")


def unzip(data, dest):
    """Unzips with the modes the zip recorded: zipfile alone drops them."""
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            for info in z.infolist():
                path = Path(z.extract(info, dest))
                mode = info.external_attr >> 16 & 0o777
                if mode and not info.is_dir():
                    path.chmod(mode)
    except zipfile.BadZipFile as e:
        raise Failed(f"the downloaded {TOP}.zip does not unzip: {e}")


def build_id(bundle):
    """The release's build id, or None for a release from before build ids."""
    stamp = bundle / "build.json"
    if not bundle.is_dir():
        raise Failed(f"the zip holds no {TOP} folder")
    if not stamp.exists():
        return None
    try:
        b = json.loads(stamp.read_text()).get("id")
    except (json.JSONDecodeError, AttributeError) as e:
        raise Failed(f"{stamp} is not a build record ({e})")
    if not isinstance(b, str):
        raise Failed(f"{stamp} names no build id")
    return b


def main():
    date, build = installed()
    print(f"INSTALLED: {date}")
    tag, url, want = release()
    print(f"RELEASE: {tag}")
    if date > tag:
        print(f"CURRENT: the installed bundle {date} is newer than the latest release {tag}")
        return 0
    data = get(url, "application/octet-stream")
    got = hashlib.sha256(data).hexdigest()
    if got != want:
        raise Failed(f"the downloaded {TOP}.zip has SHA-256 {got}, GitHub published {want}; "
                     "nothing was unzipped")
    temp = Path(tempfile.mkdtemp(prefix="claude-code-statusline-update-"))
    try:
        unzip(data, temp)
        bundle = temp / TOP
        theirs = build_id(bundle)
        # A release from before build ids: only the date tells it apart.
        newer = theirs != build if theirs else tag > date
        if not newer:
            shutil.rmtree(temp)
            print(f"CURRENT: release {tag} is what is installed")
            return 0
    except BaseException:
        shutil.rmtree(temp, ignore_errors=True)
        raise
    print(f"TEMP: {temp}")
    print(f"NEW: {bundle}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Failed as e:
        print(f"FAILED: {e}")
        sys.exit(1)
