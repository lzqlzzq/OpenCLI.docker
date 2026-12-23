#!/usr/bin/env bash
# Use --bridge only after the manual first-run extension install.
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# > 1 )) || [[ $# == 1 && $1 != --bridge ]]; then
  echo "Usage: $0 [--bridge]" >&2
  exit 64
fi
docker compose config -q
docker compose exec -T chrome /usr/bin/python3 -I -B /opt/opencli/healthcheck.py "$@"
docker compose exec -T chrome opencli --version
docker compose exec -T proxy wget -q -T 3 -O /dev/null http://127.0.0.1:19222/json/version
docker compose exec -T proxy wget -q -T 3 -O /dev/null http://127.0.0.1:29825/ping
echo 'HAProxy routes are ready'
