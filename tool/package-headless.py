"""Create and inspect a reproducible Docker Compose source kit for Mana Server."""

from gzip import GzipFile
from hashlib import sha256
from io import BytesIO
from pathlib import Path
import re
import tarfile


ROOT = Path(__file__).resolve().parents[1]
SERVER = "packages/manaserver"
# Review every input. This also excludes local .env files, state, keys,
# example content, tests, generated files and unrelated application assets.
INPUTS = (
    "compose.yaml",
    "compose.pull.yaml",
    "compose.private.yaml",
    "LICENSE",
    "assets/manaserver.png",
    "assets/fonts/dm-sans.ttf",
    "assets/fonts/fraunces.ttf",
    "site/assets/fonts/dm-sans-LICENSE.txt",
    "site/assets/fonts/fraunces-LICENSE.txt",
    "docs/headless-linux.md",
    "packages/mana_core/pubspec.yaml",
    "packages/mana_core/lib/catalog.dart",
    "packages/mana_core/lib/categories.dart",
    "packages/mana_core/lib/comic_feed.dart",
    "packages/mana_core/lib/discovery.dart",
    "packages/mana_core/lib/formats.dart",
    "packages/mana_core/lib/mana_core.dart",
    "packages/mana_core/lib/mana_format.dart",
    "packages/mana_core/lib/reading_state.dart",
    "packages/mana_core/lib/remote.dart",
    "packages/mana_core/lib/wifi_identity.dart",
    "packages/mana_core/lib/wifi_pairing.dart",
    f"{SERVER}/Dockerfile",
    f"{SERVER}/Dockerfile.dockerignore",
    f"{SERVER}/pubspec.yaml",
    f"{SERVER}/pubspec.lock",
    f"{SERVER}/bin/manaserver.dart",
    f"{SERVER}/lib/admin.dart",
    f"{SERVER}/lib/connections.dart",
    f"{SERVER}/lib/library.dart",
    f"{SERVER}/lib/ollama.dart",
    f"{SERVER}/lib/server.dart",
    f"{SERVER}/lib/sharing.dart",
    f"{SERVER}/lib/web.dart",
    f"{SERVER}/web/index.html",
    f"{SERVER}/web/app.css",
    f"{SERVER}/web/app.js",
)


def main():
    metadata = (ROOT / SERVER / "pubspec.yaml").read_text(encoding="utf8")
    version = re.search(r"(?m)^version: (\d+\.\d+\.\d+)$", metadata)[1]
    name = f"ManaServer-Docker-{version}"
    output = ROOT / "build" / "headless" / version
    output.mkdir(exist_ok=True, parents=True)
    path = output / (name + ".tar.gz")
    sources = {}
    for relative in INPUTS:
        source = ROOT / relative
        if source.resolve(strict=True) != source or not source.is_file():
            raise ValueError(f"Expected a regular file at {relative}")
        target = "README.md" if relative == "docs/headless-linux.md" else relative
        sources[name + "/" + target] = (
            source.read_bytes() if source.suffix in {".png", ".ttf"}
            else source.read_text(encoding="utf8").encode()
        )
    if f"image: manaserver:{version}\n".encode() not in sources[name + "/compose.yaml"]:
        raise ValueError("Check the Compose image tag against the server version")
    published = sources[name + "/compose.pull.yaml"]
    if f"image: ghcr.io/manareader/manaserver:{version}\n".encode() not in published:
        raise ValueError("Check the pull-only Compose image tag against the server version")
    for definition in (sources[name + "/compose.yaml"], published):
        if not re.search(rb"(?m)^    image: ollama/ollama:[0-9.]+@sha256:[a-f0-9]{64}$", definition):
            raise ValueError("The official multi-architecture Ollama image must be pinned")
    with path.open("wb") as out, GzipFile("", "wb", fileobj=out, mtime=0) as gz:
        with tarfile.open(fileobj=gz, mode="w") as archive:
            for member, data in sources.items():
                header = tarfile.TarInfo(member)
                header.size = len(data)
                archive.addfile(header, BytesIO(data))
    with tarfile.open(path, "r:gz") as archive:
        if archive.getnames() != list(sources):
            raise ValueError("Unexpected files in the deployment kit")
        for entry in archive:
            if not entry.isfile() or archive.extractfile(entry).read() != sources[entry.name]:
                raise ValueError(f"Invalid archive entry {entry.name}")
    digest = sha256(path.read_bytes()).hexdigest()
    path.with_suffix(".gz.sha256").write_bytes(f"{digest}  {path.name}\n".encode())
    print(path)


if __name__ == "__main__":
    main()
