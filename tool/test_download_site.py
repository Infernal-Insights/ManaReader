"""Offline navigation checks for the pending and published download pages."""

from html.parser import HTMLParser
from io import BytesIO
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from urllib.parse import urljoin, urlsplit

from promote_macos import promote, RELEASE
from test_promote_macos import DIGEST, IMAGE, URL


WINDOWS_VERSION = "1.0.15"
SERVER_VERSION = "0.5.0"
WINDOWS = ("https://github.com/Infernal-Insights/ManaReader/releases/download/"
           f"v{WINDOWS_VERSION}-windows-preview/Mana-Reader-Windows-x64.msi")
SERVER_RELEASE = f"https://github.com/ManaReader/ManaServer/releases/download/v{SERVER_VERSION}/"


class Page(HTMLParser):
    def __init__(self, source):
        super().__init__()
        self.ids = set()
        self.cards = []
        self.text_parts = []
        self.links = []
        self.navigation = []
        self.feed(source)
        self.close()

    def handle_data(self, data):
        self.text_parts.append(data)

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if "id" in attrs:
            self.ids.add(attrs["id"])
            if tag == "article":
                self.cards.append(attrs["id"])
        if tag == "a":
            self.links.append(attrs["href"])
            if "nav-download" in attrs.get("class", "").split():
                self.navigation.append(attrs["href"])


class DownloadSiteTest(unittest.TestCase):
    @unittest.skipUnless(shutil.which("node"), "Node.js is needed to run the static site scripts")
    def test_platform_and_legacy_links(self):
        script = Path(__file__).with_name("test-download-platform.cjs")
        result = subprocess.run(["node", "--test", str(script)], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def check_pages(self, site, expected_mac):
        pages = {}
        for path in site.rglob("index.html"):
            route = "/" + path.relative_to(site).as_posix().removesuffix("index.html")
            pages[route] = Page(path.read_text(encoding="utf-8"))
        downloads = pages["/download/"]
        self.assertEqual(downloads.cards, ["windows", "docker", "macos"])
        self.assertTrue({"windows", "macos", "docker", "download"} <= downloads.ids)
        self.assertEqual(downloads.links.count(WINDOWS), 1)
        self.assertIn(WINDOWS + ".sha256", downloads.links)
        notes = WINDOWS.replace("/download/", "/tag/").rsplit("/", 1)[0]
        self.assertIn(notes, downloads.links)
        self.assertIn(SERVER_RELEASE + "compose.pull.yaml", downloads.links)
        self.assertIn(SERVER_RELEASE.replace("/download/", "/tag/").rstrip("/"), downloads.links)
        self.assertIn("open-pairing", pages["/server/"].ids)
        self.assertIn("open-pairing", pages["/support/windows/"].ids)
        for version in (WINDOWS_VERSION, SERVER_VERSION):
            self.assertIn(version, "".join(downloads.text_parts))
            self.assertIn(version, "".join(pages["/"].text_parts))
        self.assertIn("../server/#install", downloads.links)
        self.assertIn("../support/windows/#install", downloads.links)
        self.assertIn("../macos/", downloads.links)
        self.assertIn("../download/", pages["/windows/"].links)
        self.assertIn("../support/windows/", pages["/windows/"].links)
        self.assertGreaterEqual(pages["/"].links.count("./download/"), 2)
        self.assertIn("./download/#macos", pages["/"].links)
        self.assertGreaterEqual(pages["/"].links.count("./server/"), 2)
        self.assertIn("./server/#install", pages["/"].links)
        self.assertIn("#manaserver", pages["/"].links)
        self.assertIn("../download/", pages["/server/"].links)
        self.assertIn("../server/", pages["/support/"].links)
        for route, page in pages.items():
            with self.subTest(route=route, published=bool(expected_mac)):
                visible = "".join(page.text_parts)
                self.assertIn("Mana Server", visible)
                self.assertNotIn("ManaShelf", visible)
                self.assertNotIn("pc library", visible.lower())
                self.assertNotIn("ManaServer", visible.replace("ManaReader/ManaServer/", ""))
                nav = {
                    "/windows/": [],
                    "/download/": ["/download/#download"],
                    "/support/windows/": ["/download/"],
                    "/macos/": ["/download/"],
                    "/server/": ["/download/"],
                }
                self.assertEqual([urljoin(route, h) for h in page.navigation], nav.get(route, ["/#get-reader"]))
                images = [h for h in page.links if urlsplit(h).path.endswith(".dmg")]
                self.assertEqual(images, expected_mac if route in ("/macos/", "/download/") else [])
                for href in page.links:
                    url = urlsplit(urljoin(route, href))
                    if not url.scheme and not url.netloc:
                        self.assertIn(url.path, pages, href)
                        if url.fragment:
                            self.assertIn(url.fragment, pages[url.path].ids, href)

    def test_manaserver_downloads(self):
        site = Path(__file__).resolve().parents[1] / "site"
        source = (site / "server/index.html").read_text(encoding="utf-8")
        page = Page(source)
        kit = f"ManaServer-Docker-{SERVER_VERSION}.tar.gz"
        compose = (site.parent / "compose.pull.yaml").read_text(encoding="utf-8")
        self.assertIn(f"image: ghcr.io/manareader/manaserver:{SERVER_VERSION}\n", compose)
        for name in ("compose.pull.yaml", "compose.private.yaml", kit, kit + ".sha256"):
            self.assertIn(SERVER_RELEASE + name, page.links)
        commands = "".join(page.text_parts)
        quick = "docker compose -f oci://ghcr.io/manareader/manaserver:compose up --wait"
        self.assertTrue({"install", "lan", "quick-login", "folders"} <= page.ids)
        self.assertIn(quick, commands)
        self.assertIn("MANA_BIND_IP=192.168.1.20 " + quick, commands)
        self.assertIn("docker exec manaserver /manaserver login", commands)
        self.assertLess(commands.index(quick), commands.index("mkdir manaserver"))
        self.assertIn(quick, (site.parent / "docs/headless-linux.md").read_text(encoding="utf-8"))
        self.assertIn("curl -fsSL " + SERVER_RELEASE + "compose.pull.yaml -o compose.yaml &&", commands)
        self.assertIn("docker compose up -d --pull always --wait", commands)
        self.assertIn("docker compose exec manaserver /manaserver login", commands)
        self.assertIn("MANA_BIND_IP=192.168.1.20", commands)
        self.assertIn("https://192.168.1.20:49737", commands)
        self.assertIn("Ollama", source)

    def test_desktop_downloads(self):
        origin = Path(__file__).resolve().parents[1] / "site"
        with tempfile.TemporaryDirectory() as temp:
            site = Path(temp)
            for source in origin.rglob("index.html"):
                page = site / source.relative_to(origin)
                page.parent.mkdir(parents=True, exist_ok=True)
                page.write_bytes(source.read_bytes())
            # Future releases may already have an active link in the checkout.
            home = (site / "index.html").read_text(encoding="utf-8")
            links = Page((site / "macos/index.html").read_text(encoding="utf-8")).links
            published = [href for href in links if RELEASE.fullmatch(href)]
            self.assertEqual(len(published), 0 if "In development" in home else 1)
            self.check_pages(site, published)
            response = BytesIO(IMAGE)
            response.status = 200
            response.geturl = lambda: URL
            with patch("promote_macos.urlopen", return_value=response):
                promote(site, URL, DIGEST)
            self.check_pages(site, [URL])
