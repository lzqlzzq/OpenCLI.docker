#!/usr/bin/env bash
# Stop the build if the upstream image changed its network configuration.
set -euo pipefail
conf=/defaults/default.conf
server=/lsiopy/lib/python3.13/site-packages/selkies/selkies.py
echo "745816e0c34bcf360df01f4b5e14e988b755d3adbcf198514d9d52fb121d4333  $conf" | sha256sum -c -
echo "913cf4d627890929a30ae9aa85c2d7796ffcf5744bbca79f112ddb83b64b6064  $server" | sha256sum -c -
sed -i -E '/listen \[::\]/d; s/listen (300[01]) /listen 127.0.0.1:\1 /' "$conf"
sed -i 's/0\.0\.0\.0/127.0.0.1/g' "$server"
test "$(grep -c 'listen 127.0.0.1:' "$conf")" = 2
test "$(grep -c 'listen ' "$conf")" = 2
if grep -qF '0.0.0.0' "$server"; then exit 1; fi
