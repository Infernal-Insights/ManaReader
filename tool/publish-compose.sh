#!/usr/bin/env bash
# Only publish the generated Compose file. Never include a .env or host mounts.
set -euo pipefail
[[ "$1" =~ ^compose(-[0-9]+\.[0-9]+\.[0-9]+)?$ ]]
cd "$RUNNER_TEMP/quick"
ref="ghcr.io/manareader/manaserver:$1"
(
  export DOCKER_CONFIG="$(mktemp -d /dev/shm/manaserver.XXXXXXXX)"
  trap 'docker logout ghcr.io >/dev/null' EXIT
  printf '%s' "$REGISTRY_TOKEN" | docker login ghcr.io -u "$GITHUB_ACTOR" --password-stdin
  unset REGISTRY_TOKEN
  docker compose -f compose.yaml publish -y "$ref"
)
unset REGISTRY_TOKEN

# Anonymous registry reads can lag a successful push. Wait for the intended
# images on this tag, including when replacing a previous quick install.
images=$(docker compose config --images | sort)
for attempt in {1..12}; do
  if remote=$(docker compose -f "oci://$ref" config --images | sort) && [[ "$remote" == "$images" ]]; then
    exit 0
  fi
  sleep 5
done
echo "Could not verify the public Compose package at $ref" >&2
exit 1
