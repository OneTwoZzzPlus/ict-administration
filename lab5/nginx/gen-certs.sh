#!/usr/bin/env bash
set -euo pipefail

# certs directory path
certs_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/certs"

# idempotence
if [[ -e "$certs_dir/server.crt" && "${1:-}" != "--force" ]]; then
  echo "The certificates are already in $certs_dir (to regenerate: --force)"
  exit 0
fi

mkdir -p "$certs_dir"

openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
  -keyout "$certs_dir/server.key" \
  -out "$certs_dir/server.crt" \
  -subj "/CN=gitlab.local" \
  -addext "subjectAltName=DNS:gitlab.local,DNS:registry.gitlab.local,DNS:keycloak.local,DNS:grafana.local,DNS:app.local,DNS:alertmanager.local"

chmod 600 "$certs_dir/server.key"
echo "Completed: $certs_dir"

echo "Certificate changed: run nginx/trust-registry.sh and re-import it into the browser"
