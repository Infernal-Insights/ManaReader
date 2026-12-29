"""Exercise release promotion on copies of the actual pages, without network I/O."""

import hashlib
from io import BytesIO
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest.mock import patch

from promote_macos import promote


URL = ("https://github.com/Infernal-Insights/ManaReader/releases/download/"
       "v1.0.0-rc.1/Mana-Reader-1.0.0-macOS-arm64.dmg")
IMAGE = bytes(1024 * 1024 - 128) + b"koly" + bytes(508)
DIGEST = hashlib.sha256(IMAGE).hexdigest()


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.site = Path(temp.name)
        origin = Path(__file__).resolve().parents[1] / "site"
        for path in origin.rglob("index.html"):
            page = self.site / path.relative_to(origin)
            page.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, page)
        self.home = self.site / "index.html"
        self.mac = self.site / "macos/index.html"
        self.downloads = self.site / "download/index.html"
        self.original = self.snapshot()

    def snapshot(self):
        return {p: p.read_bytes() for p in self.site.rglob("index.html")}

    def run_promotion(self, data=IMAGE, checksum=DIGEST):
        stream = BytesIO(data)
        stream.status = 200
        stream.geturl = lambda: URL
        with patch("promote_macos.urlopen", return_value=stream):
            promote(self.site, URL, checksum)

    def test_verified_release_preserves_windows(self):
        self.run_promotion()
        self.assertEqual(self.mac.read_text(encoding="utf-8").count(URL), 1)
        self.assertIn(DIGEST, self.mac.read_text(encoding="utf-8"))
        home = self.home.read_text(encoding="utf-8")
        self.assertEqual(home.count("macOS preview</a>"), 1)
        self.assertNotIn("In development", home)
        downloads = self.downloads.read_text(encoding="utf-8")
        self.assertEqual(downloads.count(URL), 1)
        self.assertNotIn("In development", downloads)
        self.assertIn('href="../macos/#checksum"', downloads)
        before = self.original[self.downloads].decode("utf-8").replace("\r\n", "\n")
        self.assertEqual(downloads.split("<!-- macos-download -->")[0], before.split("<!-- macos-download -->")[0])
        self.assertEqual(downloads.split("<!-- /macos-download -->")[1], before.split("<!-- /macos-download -->")[1])
        first = self.snapshot()
        self.run_promotion()
        self.assertEqual(self.snapshot(), first)

    def test_failures_do_not_enable_downloads(self):
        for body, digest in [(IMAGE, "0" * 64), (b"html", hashlib.sha256(b"html").hexdigest())]:
            with self.assertRaises(ValueError):
                self.run_promotion(body, digest)
        with patch("promote_macos.urlopen", side_effect=OSError):
            with self.assertRaises(OSError):
                promote(self.site, URL, DIGEST)
        self.assertEqual(self.snapshot(), self.original)

    def test_only_versioned_project_releases(self):
        with patch("promote_macos.urlopen") as fetch:
            for invalid in [URL.replace("https:", "http:"), URL.replace("v1.0.0-rc.1", "latest"),
                            URL.replace("Infernal-Insights", "another-account"), URL + "?mirror=1"]:
                with self.assertRaises(ValueError):
                    promote(self.site, invalid, DIGEST)
            fetch.assert_not_called()

    def test_incomplete_template_preserves_all_pages(self):
        for page in (self.home, self.mac, self.downloads):
            with self.subTest(page=page.name):
                page.write_text("", encoding="utf-8")
                before = self.snapshot()
                with self.assertRaises(ValueError):
                    self.run_promotion()
                self.assertEqual(self.snapshot(), before)
                page.write_bytes(self.original[page])
