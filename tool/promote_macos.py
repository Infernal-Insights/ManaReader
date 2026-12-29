"""Enable the Mac download after testing, signing, notarizing and publishing the DMG.

Run python3 tool/promote_macos.py URL SHA256 with the public GitHub release
asset URL and the checksum from the final stapled image. Review and commit
the resulting static site changes. This command does not publish anything.
"""

import argparse
import hashlib
from pathlib import Path
import re
from urllib.request import urlopen


RELEASE = re.compile(
    r"https://github\.com/Infernal-Insights/ManaReader/releases/download/"
    r"(?P<tag>v?[0-9]+\.[0-9]+\.[0-9]+[a-zA-Z0-9.+_-]*)/"
    r"Mana-Reader-[0-9][a-zA-Z0-9.+_-]*-macOS-arm64\.dmg"
)


def replace_block(page, name, content, expected):
    start, end = f"<!-- {name} -->", f"<!-- /{name} -->"
    if page.count(start) != expected or page.count(end) != expected:
        raise ValueError(f"Check the {name} placeholders in the site")
    result, count = re.subn(start + ".*?" + end, start + content + end, page, flags=re.S)
    if count != expected:
        raise ValueError(f"Malformed {name} placeholders")
    return result


def promote(site, url, checksum):
    release = RELEASE.fullmatch(url)
    if not release or not re.fullmatch(r"[a-f0-9]{64}", checksum):
        raise ValueError("Expected a versioned Mana Reader macOS arm64 release URL and SHA-256")
    digest = hashlib.sha256()
    tail = b""
    with urlopen(url, timeout=60) as response:
        if response.status != 200 or not response.geturl().startswith("https://"):
            raise ValueError("Expected a public HTTPS download")
        while chunk := response.read(1024 * 1024):
            digest.update(chunk)
            tail = (tail[-512:] + chunk)[-512:]
    # hdiutil UDZO images end in a 512-byte UDIF trailer.
    if len(tail) != 512 or tail[:4] != b"koly" or digest.hexdigest() != checksum:
        raise ValueError("The published DMG is invalid or its SHA-256 does not match")

    home, mac = site / "index.html", site / "macos/index.html"
    downloads = site / "download/index.html"
    link = '<a href="./download/#macos">macOS preview</a>'
    card = f"""
        <p class="description">One download includes Mana Server and Mana Reader.</p>
        <p class="release"><a href="https://github.com/Infernal-Insights/ManaReader/releases/tag/{release['tag']}">Mac preview · {release['tag']}</a></p>
        <a class="button" href="{url}">
          <svg class="icon" aria-hidden="true"><use href="../assets/icons.svg#download"></use></svg>Download DMG
        </a>
        <div class="links">
          <a href="../macos/">Mac setup</a>
          <a href="../macos/#checksum">SHA-256</a>
        </div>
        """
    details = f"""
        <a class="button" href="{url}">Download Mac DMG · {release['tag']}</a>
        <p>Open the disk image and drag Mana Reader to Applications.</p>
        <details id="checksum"><summary>SHA-256 checksum</summary><code>{checksum}</code></details>
        """
    landing = replace_block(home.read_text(encoding="utf-8"), "macos-link", link, 1)
    download = replace_block(mac.read_text(encoding="utf-8"), "macos-release", details, 1)
    choices = replace_block(downloads.read_text(encoding="utf-8"), "macos-download", card, 1)
    mac.write_text(download, encoding="utf-8")
    downloads.write_text(choices, encoding="utf-8")
    home.write_text(landing, encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("url")
    parser.add_argument("sha256", type=str.lower)
    args = parser.parse_args()
    try:
        promote(Path(__file__).resolve().parents[1] / "site", args.url, args.sha256)
    except (OSError, ValueError) as error:
        parser.exit(1, f"Could not enable the Mac download. {error}\n")
