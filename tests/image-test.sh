#!/usr/bin/env bash
# Whether the compose example shows Caddy a visitor's own address over IPv6,
# which is what the CrowdSec bouncer blocks by.
# Usage: tests/image-test.sh [IMAGE] (default: docker-caddy:smoke). Needs the
# Compose plugin. While it runs, port 18080 is open on every address of the machine.
#
# A Docker network in routed mode stands in for the internet, because a container
# in it calls out from its own address, as a visitor does.
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE="${1:-docker-caddy:smoke}"
ID="smoke-caddy-ipv6-$$"
PORT=18080
NET6=2001:db8:25::
FIXTURE=$(mktemp -d)

compose() {
  docker compose -p "$ID" -f compose.yaml -f "$FIXTURE/compose.yaml" "$@"
}

# shellcheck disable=SC2329  # invoked indirectly via the EXIT trap
cleanup() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    docker logs "$ID" 2>&1 | tail -40 >&2 || true
  fi
  compose down >/dev/null 2>&1 || true
  docker network rm "$ID-net" >/dev/null 2>&1 || true
  rm -rf "$FIXTURE"
}
trap 'exit 143' TERM HUP
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

mkdir "$FIXTURE/caddy"
printf 'http://:80 {\n\trespond {client_ip}\n}\n' >"$FIXTURE/caddy/Caddyfile"
chmod 755 "$FIXTURE" "$FIXTURE/caddy"
chmod 644 "$FIXTURE/caddy/Caddyfile"
cat >"$FIXTURE/compose.yaml" <<EOF
services:
  caddy:
    image: $IMAGE
    container_name: $ID
    restart: "no"
    ports: !override
      - "$PORT:80"
    volumes: !override
      - "$FIXTURE/caddy:/etc/caddy:ro"
EOF

# The visitor's wget comes from the pinned upstream image, since this one has no shell.
client=$(awk '$1 == "FROM" && $2 ~ /^caddy:/ && $4 == "donor" { print $2 }' Dockerfile)
[ -n "$client" ] || fail 'the Dockerfile names no donor image'

docker network create --ipv6 --subnet "$NET6/64" \
  -o com.docker.network.bridge.gateway_mode_ipv4=routed \
  -o com.docker.network.bridge.gateway_mode_ipv6=routed "$ID-net" >/dev/null
compose up -d
for _ in $(seq 1 30); do
  if grep -q 'serving initial configuration' <<<"$(docker logs "$ID" 2>&1)"; then
    break
  fi
  sleep 1
done

seen=$(docker run --rm --network "$ID-net" --ip6 "${NET6}a" "$client" \
  wget -q -T 10 -O - "http://[${NET6}1]:$PORT/") || fail 'Caddy does not answer a visitor over IPv6'
[ "$seen" = "${NET6}a" ] \
  || fail "Caddy sees a visitor from ${NET6}a as $seen, so CrowdSec cannot block that visitor"

printf 'docker-caddy image test: ok (Docker %s, Compose %s: Caddy sees the visitor as %s)\n' \
  "$(docker version -f '{{.Server.Version}}')" "$(docker compose version --short)" "$seen"
