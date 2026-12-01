#!/usr/bin/env bash
set -euo pipefail

# certs directory path
certs_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/certs"

if [[ ! -e "$certs_dir/server.crt" ]]; then
  echo "No certificate in $certs_dir: run nginx/gen-certs.sh first" >&2
  exit 1
fi

for host in registry.gitlab.local gitlab.local; do
  target="/etc/docker/certs.d/$host"
  sudo mkdir -p "$target"
  sudo cp "$certs_dir/server.crt" "$target/ca.crt"
  echo "Docker host now trusts $host ($target/ca.crt)"
done