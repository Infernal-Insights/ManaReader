#!/usr/bin/env bash
# Run only with a local Linux Docker engine. Use a separate, disposable project.
set -euo pipefail
cd "$(dirname "$0")/.."
web_check="$PWD/tool/check-headless-web.py"
kit="$(python3 tool/package-headless.py)"
(
  cd "$(dirname "$kit")"
  sha256sum -c "$(basename "$kit").sha256"
)
work="$(mktemp -d)"
tar -xzf "$kit" -C "$work"
cd "$work"/ManaShelf-Docker-*
export MANA_BOOKS="$work/books" MANA_BIND_IP=127.0.0.1 MANA_PORT=49736 MANA_SCAN_SECONDS=0
export MANA_PRIVATE_BOOKS="$work/private" COMPOSE_FILE=compose.yaml:compose.private.yaml MANA_WEB_PORT=49737
mkdir -m 0755 "$MANA_BOOKS" "$MANA_PRIVATE_BOOKS"
project="mana-ci-$(basename "$work" | tr '[:upper:].' '[:lower:]-')"
compose() { docker compose --project-name "$project" "$@"; }
cleanup() {
  if [[ $? != 0 ]]; then compose logs shelf || true; fi
  compose down --volumes
  cd /
  rm -rf -- "$work"
}
trap cleanup EXIT
compose config -q
# The pull-only definition must use the same mounts, project and permissions.
compose config --format json > "$work/build.json"
compose -f compose.pull.yaml -f compose.private.yaml config --format json > "$work/pull.json"
python3 - "$work" <<'PY'
import json, sys
from pathlib import Path
work = Path(sys.argv[1])
build = json.loads((work / "build.json").read_text())
pull = json.loads((work / "pull.json").read_text())
shelf = build["services"]["shelf"]
del shelf["build"]
shelf["image"] = "ghcr.io/infernal-insights/" + shelf["image"]
assert build == pull, "Pull-only Compose configuration differs from tested server"
PY
compose up --build -d --wait --wait-timeout 120
container="$(compose ps -q shelf)"
test "$(docker inspect -f '{{.Config.User}}' "$container")" = "10001:10001"
test "$(docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' "$container")" = "true"
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/books"}}{{.RW}}{{end}}{{end}}' "$container")" = "false"
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/private"}}{{.RW}}{{end}}{{end}}' "$container")" = "false"
# Inspect the image underneath the mounts, including the empty library.
docker export "$container" | python3 -c '
import sys, tarfile
from pathlib import Path
web = {f"web/{name}": Path("packages/manashelf_server/web", name)
       for name in ["index.html", "app.js", "app.css"]}
web["web/manashelf.png"] = Path("assets/manashelf.png")
for name in ["dm-sans.ttf", "fraunces.ttf"]:
    web["web/" + name] = Path("assets/fonts", name)
with tarfile.open(fileobj=sys.stdin.buffer, mode="r|*") as root:
    for entry in root:
        path = entry.name.lstrip("./")
        if path.startswith("web/"):
            if path not in web or not entry.isfile() or root.extractfile(entry).read() != web.pop(path).read_bytes():
                sys.exit("Unexpected web asset: " + path)
        if path.startswith(("books/", "private/", "data/")) or path.endswith((".cbz", ".cbr", ".epub", ".pdf", ".dart")):
            sys.exit("Unexpected content in runtime image: " + path)
if web:
    sys.exit("Missing web console assets")
'
compose exec -T shelf /shelf status | grep -F '0 books, 0 skipped, 0 readers'
url="https://127.0.0.1:$MANA_PORT"
test "$(curl --noproxy '*' -kfsS "$url/pair-ready")" = '{"open":false}'
test "$(curl --noproxy '*' -ksS -o /dev/null -w '%{http_code}' "$url/books")" = 403
python3 "$web_check" "$project" 0
# Create the scan fixture on the host only after examining the packaged image.
printf 'private' > "$MANA_PRIVATE_BOOKS/secret.txt"
printf 'scan' > "$MANA_BOOKS/check.txt"
printf 'ignored' > "$MANA_BOOKS/.hidden.txt"
compose exec -T shelf /shelf scan | grep -F '1 book, 0 skipped'
compose up --force-recreate -d --wait --wait-timeout 120
compose exec -T shelf /shelf status | grep -F '1 book, 0 skipped, 0 readers'
python3 "$web_check" "$project" 1
test "$(cat "$MANA_PRIVATE_BOOKS/secret.txt")" = private
test "$(cat "$MANA_BOOKS/check.txt")" = scan
