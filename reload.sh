#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

if [[ ! -f "$ROOT_DIR/.env" ]]; then
  echo "Falta $ROOT_DIR/.env" >&2
  exit 1
fi

COMPOSE=(
  docker compose
  --env-file "$ROOT_DIR/.env"
  -f "$ROOT_DIR/docker-compose.yml"
)

echo "==> Validando configuración de Caddy"
"${COMPOSE[@]}" exec -T caddy \
  caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile

echo "==> Recargando Caddy"
"${COMPOSE[@]}" exec -T caddy \
  caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
