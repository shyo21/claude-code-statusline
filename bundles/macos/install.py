"""Installs this folder's status line on this Mac, or updates an earlier install.

Exit codes: 0 done (DONE); 2 stopped for the person (the lines STOP and NEXT say what to ask and
how to run again); 1 a step failed (the line FAILED says which and why). HANDOFF.md says how to
read the rest of the output.
"""
import argparse
import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
HOME = Path.home()
CLAUDE = Path(os.environ.get("CLAUDE_CONFIG_DIR") or HOME / ".claude")
SETTINGS = CLAUDE / "settings.json"
THEMES = CLAUDE / "themes"
PROG_DIR = HOME / ".claude" / "statusline"
PROG = PROG_DIR / "claude-statusline"
STAMP = PROG_DIR / "source.sha256"
COMMAND = "~/.claude/statusline/claude-statusline"
STATUSLINE = {"type": "command", "command": COMMAND, "padding": 0, "refreshInterval": 5}
THEME = "custom:dark-ansi-gray"
THEME_FILE = "dark-ansi-gray.json"
SKILL_DIR = CLAUDE / "skills" / "claude-code-statusline-update"
SKILL_FILES = ["SKILL.md", "fetch.py"]
# The hashes of the skill files this installer last wrote: a copy that matches neither them nor the
# bundle's was edited by someone.
SKILL_STAMP = PROG_DIR / "skill.json"
# The bundle's build id, which the update skill compares with a release's.
BUILD = PROG_DIR / "build.json"
# An install without an installed CHANGELOG.md came from the first bundle, which did not copy it.
FIRST_BUNDLE = "2026-12-06"
KEYS = {
    "usage": "the usage part may read Claude Code's login token and call the usage endpoint",
    "statusline": "replace the statusLine already in settings.json",
    "theme-file": "replace a themes/dark-ansi-gray.json that differs from this bundle's",
    "skill": "replace an edited file of the claude-code-statusline-update skill",
    "skill-folder": "remove files this bundle never shipped from the claude-code-statusline-update skill folder",
}


class Stop(Exception):
    def __init__(self, reason, needs):
        super().__init__(reason)
        self.reason, self.needs = reason, needs


class Fail(Exception):
    pass


def consent_stop(key, reason):
    raise Stop(reason, f"ask the person; if they agree, run again with --yes {key}")


def say(line):
    print(line, flush=True)


def changelog_dates(path):
    return re.findall(r"^## (\d{4}-\d{2}-\d{2})$", Path(path).read_text(), re.M)


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def read_settings():
    if not SETTINGS.exists():
        return {}
    try:
        data = json.loads(SETTINGS.read_text())
    except json.JSONDecodeError as e:
        raise Stop(f"{SETTINGS} is not plain JSON ({e})",
                   "fix the file by hand (comments and trailing commas are not read), then run again")
    if not isinstance(data, dict):
        raise Stop(f"{SETTINGS} holds a {type(data).__name__}, not an object", "fix the file by hand, then run again")
    return data


class Backup:
    def __init__(self):
        self.dir = HOME / f"claude-statusline-backup-{datetime.date.today().isoformat()}"
        self.used = False

    def save(self, path):
        """Copies path, a file or a folder, into the dated backup folder, keeping its place under
        HOME. The first copy of the day stays: a later run must not replace the state before the
        first change."""
        path = Path(path)
        if not path.exists():
            return
        try:
            rel = path.absolute().relative_to(HOME)
        except ValueError:
            rel = Path(*path.absolute().parts[1:])
        dest = self.dir / rel
        self.used = True
        if dest.exists():
            return
        dest.parent.mkdir(parents=True, exist_ok=True)
        if path.is_dir():
            shutil.copytree(path, dest, symlinks=True)
        else:
            shutil.copy2(path, dest)


def replace_file(src_bytes, dest):
    """Writes dest through a new file moved into place: a link there is replaced, not written
    through, and a program being run keeps its old copy until it ends."""
    dest = Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(f".{dest.name}.new")
    tmp.write_bytes(src_bytes)
    os.replace(tmp, dest)


def requirements():
    for tool, why in (("swiftc", "compiles the program"), ("git", "the tests and the status line call it")):
        if not shutil.which(tool):
            raise Stop(f"{tool} is missing ({why}); it comes with Apple's Command Line Tools",
                       "ask the person to run `xcode-select --install` and finish its dialog, then run again")


def plan(args, data):
    """Every question, before anything changes."""
    first = not PROG.exists()
    if first and "usage" not in args.yes:
        raise Stop("the usage part reads Claude Code's login token from the macOS Keychain and calls "
                   "GET https://api.anthropic.com/api/oauth/usage, the undocumented endpoint Claude Code's "
                   "/usage screen uses, at most once every five minutes across all sessions; there is no "
                   "switch to turn it off (HANDOFF.md, \"Tell the person before installing\")",
                   "ask the person whether to go on; if they agree, run again with --yes usage, "
                   "and if not, install nothing")
    current = data.get("statusLine")
    if current is not None and (not isinstance(current, dict) or current.get("command") != COMMAND) \
            and "statusline" not in args.yes:
        consent_stop("statusline", f"{SETTINGS} already has a statusLine: {json.dumps(current)}. Show it to the "
                                   "person; it stays in the backup if replaced")
    theme = data.get("theme")
    if args.theme is None:
        want_theme = theme == THEME
        if first and not want_theme:
            other = f" They use the theme {theme!r}, which it would replace." if theme else ""
            raise Stop("the theme dark-ansi-gray is Claude Code's dark-ansi with the dim text brightened, so the "
                       "status line's connecting words show white; on any theme other than dark-ansi it also "
                       "switches the whole interface to the terminal's ANSI palette." + other,
                       "ask the person whether they want it; run again with --theme, or with --no-theme")
    else:
        want_theme = args.theme
    if want_theme:
        dest = THEMES / THEME_FILE
        if (dest.is_symlink() or (dest.exists() and dest.read_bytes() != (HERE / "theme" / THEME_FILE).read_bytes())) \
                and "theme-file" not in args.yes:
            where = f"a link to {os.readlink(dest)}" if dest.is_symlink() else "a file that differs from this bundle's"
            consent_stop("theme-file", f"{dest} is {where}: someone made or edited it. Compare it with "
                                       f"{HERE / 'theme' / THEME_FILE}")
    plan_skill(args)
    return first, want_theme


def skill_stamp():
    if not SKILL_STAMP.exists():
        return {}
    try:
        data = json.loads(SKILL_STAMP.read_text())
    except json.JSONDecodeError as e:
        raise Stop(f"{SKILL_STAMP} is not JSON ({e})", "show it to the person; this installer wrote it, and it can be deleted")
    if not isinstance(data, dict):
        raise Stop(f"{SKILL_STAMP} holds a {type(data).__name__}, not an object",
                   "show it to the person; this installer wrote it, and it can be deleted")
    return data


def plan_skill(args):
    if SKILL_DIR.is_symlink():
        raise Stop(f"{SKILL_DIR} is a link to {os.readlink(SKILL_DIR)}, not a folder this installer made",
                   "show it to the person; remove the link if they agree, then run again")
    extra = sorted(p.name for p in SKILL_DIR.iterdir() if p.name not in SKILL_FILES) if SKILL_DIR.exists() else []
    if extra and "skill-folder" not in args.yes:
        consent_stop("skill-folder", f"{SKILL_DIR} holds files this bundle never shipped: {', '.join(extra)}; "
                                     "they would be removed (with a backup)")
    stamp = skill_stamp()
    for name in SKILL_FILES:
        dest, src = SKILL_DIR / name, HERE / "skill" / SKILL_DIR.name / name
        if not (dest.exists() or dest.is_symlink()) or (not dest.is_symlink() and dest.read_bytes() == src.read_bytes()):
            continue
        if (dest.is_symlink() or sha256(dest) != stamp.get(name)) and "skill" not in args.yes:
            where = f"a link to {os.readlink(dest)}" if dest.is_symlink() else "a file this installer did not write"
            consent_stop("skill", f"{dest} is {where}: someone edited it. Compare it with {src} and carry the edit "
                                  "over if it is still wanted")


def run_tests():
    say("running the tests (statusline.test.sh)")
    r = subprocess.run(["bash", str(HERE / "statusline.test.sh")], capture_output=True, text=True)
    lines = (r.stdout + r.stderr).strip().splitlines()
    last = lines[-1] if lines else ""
    if r.returncode != 0 or not re.fullmatch(r"\d+ passed, 0 failed", last):
        raise Fail("the tests failed on this Mac:\n" + "\n".join(lines[-20:]))
    say(f"ok: tests: {last}")


def install_program():
    digest = sha256(HERE / "statusline.swift")
    if PROG.exists() and STAMP.exists() and STAMP.read_text().strip() == digest:
        say(f"ok: {PROG} is current")
        return
    PROG_DIR.mkdir(parents=True, exist_ok=True)
    new = PROG_DIR / ".claude-statusline.new"
    r = subprocess.run(["swiftc", "-O", "-swift-version", "5", "-o", str(new), str(HERE / "statusline.swift")],
                       capture_output=True, text=True)
    if r.returncode != 0:
        new.unlink(missing_ok=True)
        raise Fail("swiftc failed:\n" + (r.stderr or r.stdout).strip())
    # A new inode: a session drawing with the old program keeps running it.
    os.replace(new, PROG)
    STAMP.write_text(digest + "\n")
    say(f"changed: compiled {PROG}")


def news():
    installed = PROG_DIR / "CHANGELOG.md"
    have = changelog_dates(installed)[0] if installed.exists() and changelog_dates(installed) else FIRST_BUNDLE
    newer = [d for d in changelog_dates(HERE / "CHANGELOG.md") if d > have]
    if newer:
        say(f"CHANGES: CHANGELOG.md has entries newer than the installed copy ({have}): {', '.join(newer)}")


def install_changelog():
    dest = PROG_DIR / "CHANGELOG.md"
    src = (HERE / "CHANGELOG.md").read_bytes()
    if dest.exists() and not dest.is_symlink() and dest.read_bytes() == src:
        say(f"ok: {dest} is current")
        return
    replace_file(src, dest)
    say(f"changed: installed {dest}")


def install_skill(backup):
    if SKILL_DIR.exists():
        for p in sorted(SKILL_DIR.iterdir()):
            if p.name not in SKILL_FILES:
                backup.save(p)
                shutil.rmtree(p) if p.is_dir() and not p.is_symlink() else p.unlink()
                say(f"changed: removed {p} (backup in {backup.dir})")
    stamp = {}
    for name in SKILL_FILES:
        src, dest = (HERE / "skill" / SKILL_DIR.name / name).read_bytes(), SKILL_DIR / name
        stamp[name] = hashlib.sha256(src).hexdigest()
        if dest.exists() and not dest.is_symlink() and dest.read_bytes() == src:
            say(f"ok: {dest} is current")
            continue
        backup.save(dest)
        replace_file(src, dest)
        say(f"changed: installed {dest}")
    if skill_stamp() != stamp:
        replace_file((json.dumps(stamp, indent=1, sort_keys=True) + "\n").encode(), SKILL_STAMP)


def record_build():
    """Keeps the bundle's build id beside the program. A folder without one (a repository checkout)
    leaves none rather than an earlier bundle's: the update skill then says it cannot compare."""
    src = HERE / "build.json"
    if src.exists():
        if not (BUILD.exists() and BUILD.read_bytes() == src.read_bytes()):
            replace_file(src.read_bytes(), BUILD)
    else:
        BUILD.unlink(missing_ok=True)


def write_settings(data, want_theme, backup):
    changed = []
    current = data.get("statusLine")
    if not (isinstance(current, dict) and current.get("command") == COMMAND):
        data["statusLine"] = dict(STATUSLINE)
        changed.append("statusLine")
    if want_theme and data.get("theme") != THEME:
        data["theme"] = THEME
        changed.append("theme")
    if not changed:
        say(f"ok: {SETTINGS} has the statusLine" + (" and the theme" if want_theme else ""))
        return
    backup.save(SETTINGS)
    replace_file((json.dumps(data, indent=2, ensure_ascii=False) + "\n").encode(), SETTINGS)
    say(f"changed: set {' and '.join(changed)} in {SETTINGS}")


def install_theme(backup):
    src = (HERE / "theme" / THEME_FILE).read_bytes()
    dest = THEMES / THEME_FILE
    if dest.exists() and not dest.is_symlink() and dest.read_bytes() == src:
        say(f"ok: {dest} is current")
        return
    backup.save(dest)
    replace_file(src, dest)
    say(f"changed: installed {dest}")


def check():
    """One live render in a throwaway repository: two lines, the first naming it and its branch."""
    with tempfile.TemporaryDirectory() as t:
        repo = Path(t) / "statusline-check"
        repo.mkdir()
        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
        payload = json.dumps({"cwd": str(repo), "model": {"display_name": "Test"}})
        r = subprocess.run([str(PROG)], input=payload, capture_output=True, text=True, cwd=repo, timeout=30)
    lines = [re.sub(r"\x1b\[[0-9;]*m", "", l) for l in r.stdout.splitlines() if l.strip()]
    if r.returncode != 0 or len(lines) != 2 or "statusline-check" not in lines[0] or "main" not in lines[0]:
        raise Fail(f"the check render did not draw the two lines (exit {r.returncode}):\n{r.stdout}{r.stderr}")
    say(f"ok: check render: {lines[0].strip()}")


def main():
    p = argparse.ArgumentParser(prog="install.sh", description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--yes", action="append", default=[], metavar="KEY",
                   help="the person agreed to: " + "; ".join(f"{k} ({v})" for k, v in KEYS.items()))
    g = p.add_mutually_exclusive_group()
    g.add_argument("--theme", dest="theme", action="store_true", default=None,
                   help="install the dark-ansi-gray theme and select it")
    g.add_argument("--no-theme", dest="theme", action="store_false", help="leave the theme as it is")
    args = p.parse_args()
    unknown = [k for k in args.yes if k not in KEYS]
    if unknown:
        p.error("unknown --yes key: " + ", ".join(unknown))

    bundle = changelog_dates(HERE / "CHANGELOG.md")[0]
    say(f"claude-code-statusline macOS bundle {bundle}: {'update' if PROG.exists() else 'install'}")
    backup = Backup()
    try:
        requirements()
        data = read_settings()
        first, want_theme = plan(args, data)
        run_tests()
        if not first:
            news()
        install_program()
        install_changelog()
        install_skill(backup)
        write_settings(data, want_theme, backup)
        if want_theme:
            install_theme(backup)
        check()
        record_build()
    except Stop as e:
        say(f"STOP: {e.reason}")
        say(f"NEXT: {e.needs}")
        return 2
    except Fail as e:
        say(f"FAILED: {e}")
        return 1
    if backup.used:
        say(f"backups of everything changed: {backup.dir}")
    say("DONE")
    if first:
        say("PERSON: look at the status line in Claude Code, the branch icon included (a box means the terminal "
            "font is not a Nerd Font); running sessions pick it up by themselves, and the usage part appears "
            "after the next response")
    return 0


if __name__ == "__main__":
    sys.exit(main())
