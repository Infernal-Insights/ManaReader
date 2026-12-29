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
cd "$work"/ManaServer-Docker-*
export MANA_BOOKS="$work/books" MANA_BIND_IP=127.0.0.1 MANA_PORT=49736 MANA_SCAN_SECONDS=0
export MANA_PRIVATE_BOOKS="$work/private" COMPOSE_FILE=compose.yaml:compose.private.yaml MANA_WEB_PORT=49737
mkdir -m 0755 "$MANA_BOOKS" "$MANA_PRIVATE_BOOKS"
project="mana-ci-$(basename "$work" | tr '[:upper:].' '[:lower:]-')"
compose() { docker compose --project-name "$project" "$@"; }
cleanup() {
  if [[ $? != 0 ]]; then compose logs manaserver || true; fi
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
assert set(build["services"]) == {"manaserver", "ollama"}
server = build["services"]["manaserver"]
ollama = build["services"]["ollama"]
assert server["depends_on"]["ollama"]["condition"] == "service_healthy"
assert server["depends_on"]["ollama"].get("required", True)
assert server["environment"]["OLLAMA_HOST"] == "http://ollama:11434"
assert not ollama.get("ports") and not ollama.get("profiles")
assert ollama["environment"]["OLLAMA_NO_CLOUD"] == "1"
assert ollama["healthcheck"]["test"] == ["CMD", "/bin/ollama", "list"]
assert [(v["source"], v["target"]) for v in ollama["volumes"]] == [("ollama-data", "/root/.ollama")]
assert server.pop("pull_policy") == "build"
del server["build"]
server["image"] = "ghcr.io/manareader/" + server["image"]
assert build == pull, "Pull-only Compose configuration differs from tested server"
PY
compose up --build -d --wait --wait-timeout 180
test "$(docker inspect -f '{{.State.Health.Status}}' "$(compose ps -q ollama)")" = healthy
compose exec -T manaserver /manaserver status | grep -F 'Ollama connected. Local models: 0.'
container="$(compose ps -q manaserver)"
test "$(docker inspect -f '{{.Config.User}}' "$container")" = "10001:10001"
test "$(docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' "$container")" = "true"
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/books"}}{{.RW}}{{end}}{{end}}' "$container")" = "false"
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/private"}}{{.RW}}{{end}}{{end}}' "$container")" = "false"
# Inspect the image underneath the mounts, including the empty library.
docker export "$container" | python3 -c '
import sys, tarfile
from pathlib import Path
web = {f"web/{name}": Path("packages/manaserver/web", name)
       for name in ["index.html", "app.js", "app.css"]}
web["web/manaserver.png"] = Path("assets/manaserver.png")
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
compose exec -T manaserver /manaserver status | grep -F '0 books, 0 skipped, 0 readers'
url="https://127.0.0.1:$MANA_PORT"
check_pairing() {
  curl --noproxy '*' -kfsS "$url/pair-ready" | python3 -c '
import json, sys
ready = json.load(sys.stdin)
assert ready["open"] is False, ready
assert ready["openPairing"] is (sys.argv[1] == "open"), ready
' "$1"
}
check_pairing approval
test "$(curl --noproxy '*' -ksS -o /dev/null -w '%{http_code}' "$url/books")" = 403
python3 "$web_check" "$project" 0
compose exec -T manaserver /manaserver pairing open
check_pairing open
# Open pairing allows enrollment, not anonymous library access.
test "$(curl --noproxy '*' -ksS -o /dev/null -w '%{http_code}' "$url/books")" = 403
# Create the scan fixture on the host only after examining the packaged image.
printf 'private' > "$MANA_PRIVATE_BOOKS/secret.txt"
printf 'scan' > "$MANA_BOOKS/check.txt"
printf 'ignored' > "$MANA_BOOKS/.hidden.txt"
compose exec -T manaserver /manaserver scan | grep -F '1 book, 0 skipped'
# A running server must detect loss of Ollama, then recover without a new identity.
compose stop ollama
if compose exec -T manaserver /manaserver health; then
  echo "Server reported healthy without Ollama" >&2
  exit 1
fi
compose up -d --wait --wait-timeout 120 ollama
compose exec -T manaserver /manaserver health
compose up --no-build --force-recreate -d --wait --wait-timeout 180
compose exec -T manaserver /manaserver status | grep -F '1 book, 0 skipped, 0 readers'
check_pairing open
compose exec -T manaserver /manaserver pairing approval
check_pairing approval
python3 "$web_check" "$project" 1
test "$(cat "$MANA_PRIVATE_BOOKS/secret.txt")" = private
test "$(cat "$MANA_BOOKS/check.txt")" = scan
