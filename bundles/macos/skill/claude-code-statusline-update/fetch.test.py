#!/usr/bin/env python3
"""Tests for fetch.py against a stand-in for GitHub's release API: python3 fetch.test.py"""
import hashlib
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

FETCH = Path(__file__).resolve().parent / "fetch.py"
TOP = "claude-code-statusline-macos"


def bundle_zip(build: "str | None" = "b-new", top=TOP, stamp=None):
    """A release zip: build.json with that id (none for build=None, raw text for stamp), an
    executable install.sh to see modes kept, a folder entry that allows no writes, and a file with
    no mode at all, as a zip made on Windows has."""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        d = zipfile.ZipInfo(f"{top}/locked/")
        d.external_attr = (0o40555 << 16) | 0x10
        z.writestr(d, "")
        z.writestr(f"{top}/locked/inside.txt", "inside\n")
        z.writestr(f"{top}/no-mode.txt", "no mode\n")
        z.writestr(f"{top}/CHANGELOG.md", "## 2026-12-20\n")
        sh = zipfile.ZipInfo(f"{top}/install.sh")
        sh.external_attr = 0o755 << 16
        z.writestr(sh, "#!/bin/bash\n")
        if stamp is not None:
            z.writestr(f"{top}/build.json", stamp)
        elif build is not None:
            z.writestr(f"{top}/build.json", json.dumps({"id": build}))
    return without_mode(buf.getvalue(), f"{top}/no-mode.txt")


def without_mode(data, name):
    """Zeroes the external attributes of name's central directory entry: zipfile writes a mode for
    every entry, even one whose ZipInfo says 0."""
    entry = data.rindex(b"PK\x01\x02", 0, data.index(name.encode(), data.index(b"PK\x01\x02")))
    assert data[entry + 46:entry + 46 + len(name)] == name.encode()
    return data[:entry + 38] + b"\0\0\0\0" + data[entry + 42:]


class GitHub(ThreadingHTTPServer):
    """Answers /release with self.release (status, JSON-able or raw bytes) and /asset with
    self.asset, counting asset downloads."""

    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.release: tuple = (200, {})
        self.asset, self.downloads = b"", 0

    @property
    def base(self):
        return f"http://127.0.0.1:{self.server_address[1]}"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        gh: GitHub = self.server  # type: ignore[assignment]
        if self.path == "/release":
            code, body = gh.release
            data = body if isinstance(body, bytes) else json.dumps(body).encode()
        elif self.path == "/asset":
            gh.downloads += 1
            code, data = 200, gh.asset
        else:
            code, data = 404, b"{}"
        self.send_response(code)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, format, *args):
        pass


class Fetch(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.home, self.tmp = self.root / "home", self.root / "tmp"
        self.tmp.mkdir()
        self.gh = GitHub()
        threading.Thread(target=self.gh.serve_forever, daemon=True).start()
        self.addCleanup(self.gh.server_close)
        self.addCleanup(self.gh.shutdown)
        self.record("2026-12-11", {"id": "b-old"})

    def record(self, date, build):
        """The installer's record: CHANGELOG.md with that newest date (None: no file), and
        build.json holding build (None: no file; a string is written as is)."""
        d = self.home / ".claude/statusline"
        d.mkdir(parents=True, exist_ok=True)
        for name, data in (("CHANGELOG.md", date and f"# Changes\n\n## {date}\n\n- x\n\n## 2026-12-01\n"),
                           ("build.json", build if isinstance(build, str) or build is None else json.dumps(build))):
            (d / name).unlink(missing_ok=True)
            if data is not None:
                (d / name).write_text(data)

    def publish(self, tag="2026-12-20", data=None, digest=None, name=f"{TOP}.zip", url=True):
        data = bundle_zip() if data is None else data
        self.gh.asset = data
        asset = {"name": name, "digest": "sha256:" + hashlib.sha256(data).hexdigest() if digest is None else digest}
        if url:
            asset["browser_download_url"] = self.gh.base + "/asset"
        self.gh.release = (200, {"tag_name": tag, "assets": [{"name": "other.zip"}, asset]})

    def fetch(self, api=None):
        env = {**os.environ, "HOME": str(self.home), "TMPDIR": str(self.tmp),
               "CLAUDE_STATUSLINE_UPDATE_API": api or self.gh.base + "/release"}
        r = subprocess.run([sys.executable, str(FETCH)], env=env, capture_output=True, text=True, timeout=60)
        self.out = r.stdout
        self.last = r.stdout.strip().splitlines()[-1] if r.stdout.strip() else ""
        return r

    def assertLeftNothing(self):
        self.assertEqual(list(self.tmp.iterdir()), [], "the temporary folder was left behind")

    def assertFailed(self, r, *words):
        self.assertEqual(r.returncode, 1, self.out + r.stderr)
        self.assertTrue(self.last.startswith("FAILED: "), self.out)
        for w in words:
            self.assertIn(w, self.last)
        self.assertLeftNothing()

    def test_a_different_build_is_new_and_left_unzipped(self):
        self.publish()
        r = self.fetch()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("INSTALLED: 2026-12-11\nRELEASE: 2026-12-20\n", self.out)
        self.assertTrue(self.last.startswith("NEW: "), self.out)
        bundle = Path(self.last.removeprefix("NEW: "))
        self.assertEqual(bundle.name, TOP)
        temp = [l.removeprefix("TEMP: ") for l in self.out.splitlines() if l.startswith("TEMP: ")]
        self.assertEqual(temp, [str(bundle.parent)])
        self.assertEqual(bundle.parent.parent.resolve(), self.tmp.resolve())
        self.assertEqual((bundle / "CHANGELOG.md").read_text(), "## 2026-12-20\n")
        self.assertEqual((bundle / "install.sh").stat().st_mode & 0o777, 0o755)
        self.assertEqual((bundle / "no-mode.txt").read_text(), "no mode\n")
        self.assertEqual((bundle / "locked" / "inside.txt").read_text(), "inside\n")

    def test_the_installed_build_is_current_and_leaves_nothing(self):
        self.publish(data=bundle_zip(build="b-old"))
        r = self.fetch()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.last, "CURRENT: release 2026-12-20 is what is installed")
        self.assertNotIn("TEMP: ", self.out)
        self.assertLeftNothing()

    def test_a_same_day_re_release_is_new(self):
        self.publish(tag="2026-12-11")
        self.assertEqual(self.fetch().returncode, 0)
        self.assertTrue(self.last.startswith("NEW: "), self.out)

    def test_an_install_newer_than_the_release_downloads_nothing(self):
        self.record("2026-12-21", {"id": "b-old"})
        self.publish()
        self.assertEqual(self.fetch().returncode, 0)
        self.assertEqual(self.last, "CURRENT: the installed bundle 2026-12-21 is newer than the latest release 2026-12-20")
        self.assertEqual(self.gh.downloads, 0)
        self.assertLeftNothing()

    def test_a_release_from_before_build_ids_goes_by_date(self):
        self.publish(tag="2026-12-11", data=bundle_zip(build=None))
        self.assertEqual(self.fetch().returncode, 0)
        self.assertEqual(self.last, "CURRENT: release 2026-12-11 is what is installed")
        self.assertLeftNothing()
        self.publish(tag="2026-12-12", data=bundle_zip(build=None))
        self.assertEqual(self.fetch().returncode, 0)
        self.assertTrue(self.last.startswith("NEW: "), self.out)

    def test_a_digest_that_does_not_match_installs_nothing(self):
        self.publish(digest="sha256:" + "0" * 64)
        self.assertFailed(self.fetch(), "has SHA-256", "GitHub published " + "0" * 64, "nothing was unzipped")

    def test_no_digest_fails(self):
        self.publish(digest="")
        self.assertFailed(self.fetch(), f"GitHub gave no SHA-256 for {TOP}.zip of release 2026-12-20")
        self.assertEqual(self.gh.downloads, 0)

    def test_no_download_address_fails(self):
        self.publish(url=False)
        self.assertFailed(self.fetch(), "GitHub gave no download address")

    def test_no_asset_for_this_os_fails(self):
        self.publish(name="claude-code-statusline-windows.zip")
        self.assertFailed(self.fetch(), f"release 2026-12-20 has no {TOP}.zip")

    def test_a_tag_that_is_not_a_date_fails(self):
        self.publish(tag="v1.0")
        self.assertFailed(self.fetch(), "the latest release's tag 'v1.0' is not a date")

    def test_an_error_from_github_fails_with_its_code(self):
        self.gh.release = (403, b'{"message": "API rate limit exceeded"}')
        self.assertFailed(self.fetch(), "GitHub answered 403", "API rate limit exceeded")

    def test_an_answer_that_is_not_an_object_fails(self):
        self.gh.release = (200, b"[1]")
        self.assertFailed(self.fetch(), "the latest release's tag None is not a date")

    def test_a_tag_that_is_not_a_string_fails(self):
        self.gh.release = (200, {"tag_name": 20261220, "assets": []})
        self.assertFailed(self.fetch(), "the latest release's tag 20261220 is not a date")

    def test_a_release_without_assets_fails(self):
        for assets in ({}, {"assets": None}):
            self.gh.release = (200, {"tag_name": "2026-12-20", **assets})
            self.assertFailed(self.fetch(), f"release 2026-12-20 has no {TOP}.zip")

    def test_an_answer_that_is_not_json_fails(self):
        self.gh.release = (200, b"<html>")
        self.assertFailed(self.fetch(), "is not JSON")

    def test_an_unreachable_github_fails(self):
        self.assertFailed(self.fetch(api="http://127.0.0.1:9/release"), "could not reach")

    def test_a_download_that_is_not_a_zip_fails(self):
        self.publish(data=b"not a zip")
        self.assertFailed(self.fetch(), "does not unzip")

    def test_a_zip_without_the_bundle_folder_fails(self):
        self.publish(data=bundle_zip(top="something-else"))
        self.assertFailed(self.fetch(), f"the zip holds no {TOP} folder")

    def test_a_damaged_build_record_fails(self):
        self.publish(data=bundle_zip(stamp="not json"))
        self.assertFailed(self.fetch(), "is not a build record")
        self.publish(data=bundle_zip(stamp='{"id": 7}'))
        self.assertFailed(self.fetch(), "names no build id")

    def test_no_installed_changelog_fails(self):
        self.record(None, {"id": "b-old"})
        self.publish()
        self.assertFailed(self.fetch(), "/.claude/statusline/CHANGELOG.md", "was not installed here by its installer")
        self.assertEqual(self.gh.downloads, 0)

    def test_a_changelog_without_a_date_fails(self):
        self.record(None, {"id": "b-old"})
        (self.home / ".claude/statusline/CHANGELOG.md").write_text("# Changes\n")
        self.assertFailed(self.fetch(), "names no bundle date")

    def test_no_build_record_fails(self):
        self.record("2026-12-11", None)
        self.publish()
        self.assertFailed(self.fetch(), "/.claude/statusline/build.json", "repository checkout")
        self.assertEqual(self.gh.downloads, 0)

    def test_a_damaged_installed_build_record_fails(self):
        self.record("2026-12-11", "{")
        self.assertFailed(self.fetch(), "is not a build record")
        self.record("2026-12-11", "[1]")
        self.assertFailed(self.fetch(), "is not a build record")
        self.record("2026-12-11", '{"id": 7}')
        self.assertFailed(self.fetch(), "names no build id")

if __name__ == "__main__":
    unittest.main()
