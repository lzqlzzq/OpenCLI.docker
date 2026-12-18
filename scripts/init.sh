#!/usr/bin/env bash
# Never display or replace a desktop password during initialization.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
if [[ -e desktop.password || -L desktop.password ]]; then
  echo 'desktop.password already exists. Keeping it unchanged.' >&2
  exit 1
fi
password=$(openssl rand -hex 24)
set -C
printf '%s\n' "$password" >desktop.password
echo 'Created desktop.password. Keep it private.'
