"""Generate the registry-hosted Compose file from the pull-only release."""

import json
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
IMAGE = "ghcr.io/manareader/manaserver"


def quick_compose(digest):
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        raise ValueError("Expected a multi-platform image digest")
    # Keep the LAN and port variables for the person installing the package.
    # Do not publish paths, project-specific volume names or CI environment values.
    spec = json.loads(subprocess.check_output([
        "docker", "compose", "-f", str(ROOT / "compose.pull.yaml"), "config",
        "--no-interpolate", "--no-path-resolution", "--no-normalize", "--format", "json",
    ]))
    spec["name"] = "manaserver-quick"
    services = spec["services"]
    if set(services) != {"manaserver", "ollama"}:
        raise ValueError("Expected the two Mana Server services")
    server = services["manaserver"]
    metadata = (ROOT / "packages/manaserver/pubspec.yaml").read_text(encoding="utf-8")
    version = re.search(r"(?m)^version: (\d+\.\d+\.\d+)$", metadata)[1]
    if server["image"] != f"{IMAGE}:{version}":
        raise ValueError("The published image must match the release")
    server["image"] += "@" + digest
    server["container_name"] = "manaserver"
    # Compose publish validates the file before substituting variables. Use
    # long-form ports so it can parse the rules without knowing the LAN IP.
    ports = []
    for rule in server["ports"]:
        bind, published, target = re.fullmatch(
            r"(\$\{.+\}):(\$\{MANA_(?:WEB_)?PORT:-\d+\}):(\d+)/tcp", rule
        ).groups()
        ports.append({"host_ip": bind, "published": published, "target": int(target), "protocol": "tcp"})
    server["ports"] = ports
    # Docker Compose OCI artifacts cannot contain host bind mounts. The image
    # already has an empty /books. Both kinds of imports live under /data.
    server["volumes"] = [v for v in server["volumes"] if v["target"] != "/books"]
    for service, source, target in [
        (server, "shelf-state", "/data"), (services["ollama"], "ollama-data", "/root/.ollama")
    ]:
        mount, = service["volumes"]
        if (mount["type"], mount["source"], mount["target"]) != ("volume", source, target):
            raise ValueError("Unexpected storage configuration")
    return spec


if __name__ == "__main__":
    print(json.dumps(quick_compose(sys.argv[1]), indent=2))
