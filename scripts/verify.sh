#!/usr/bin/env bash
# Use --bridge only after the manual first-run extension install.
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# > 1 )) || [[ $# == 1 && $1 != --bridge ]]; then
  echo "Usage: $0 [--bridge]" >&2
  exit 64
fi
docker compose config -q
docker compose exec -T chrome /usr/bin/python3 -I -B /opt/opencli/check.py "$@"
docker compose exec -T chrome opencli --version
