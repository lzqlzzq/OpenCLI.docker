#!/usr/bin/env bash
# Only run on a fresh CI runner with a disposable desktop and profile volume.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true ]] || exit 64
host=(node_modules/.bin/opencli)
container=(docker compose exec -T chrome opencli)
marker=$(cat /proc/sys/kernel/random/uuid)

wait_for_storage() {
  # Chrome batches localStorage writes. The bridge can read them before they reach disk.
  docker compose exec -T -u abc chrome sh -ec '
    for i in $(seq 1 30); do
      if grep -Fq "$1" "/config/chrome-cdt-profile/Default/Local Storage/leveldb/"*; then
        exit 0
      fi
      sleep 1
    done
    echo "Chrome did not persist the test marker" >&2
    exit 1
  ' sh "$marker"
}

check_hn() {
  "$@" hackernews top --limit 1 -f json |
    jq -e '.ok and (.data[0].id > 0) and (.data[0].title | length > 0)'
}

for attempt in 1 2 3; do
  docker compose up -d --no-build --force-recreate --wait --wait-timeout 180
  # The release job must publish the exact image that passed these checks.
  test "$(docker inspect --format '{{.Image}}' "$(docker compose ps -q chrome)")" = \
    "$(docker image inspect --format '{{.Id}}' openclid:local)"
  ./scripts/verify.sh
  test "$(curl -sS -o /dev/null -w '%{http_code}' http://127.0.0.1:3000/)" = 401
  test "$(curl -ksS -o /dev/null -w '%{http_code}' https://127.0.0.1:3001/)" = 401
  # Send credentials over stdin so the password stays out of the process list.
  printf 'user = "%s:%s"\n' "${DESKTOP_USER:-opencli}" "$(<desktop.password)" |
    curl -ksS --config - -o /dev/null -w '%{http_code}\n' https://127.0.0.1:3001/ | grep -x 200
  curl -fsS http://127.0.0.1:9222/json/version | jq -e '.webSocketDebuggerUrl | startswith("ws://127.0.0.1:9222/")'
  if [[ $attempt == 1 ]]; then
    echo 'Check Hacker News from container and host'
    check_hn "${container[@]}"
    check_hn "${host[@]}"
    docker compose logs chrome | grep -F 'OpenCLI extension registered'
  elif [[ $attempt == 2 ]]; then
    docker compose logs chrome | grep -F 'OpenCLI extension reloaded'
  elif docker compose logs chrome | grep -E 'Preparing the OpenCLI extension|OpenCLI extension reloaded'; then
    echo 'An unchanged extension was installed or reloaded again' >&2
    exit 1
  fi
  docker compose exec -T -u abc chrome cmp /opt/opencli/bridge.sha256 /config/chrome-cdt-profile/.openclid-bridge.sha256
  for i in {1..40}; do
    if curl -fsS -H 'X-OpenCLI: 1' http://127.0.0.1:19825/status |
      jq -e '.ok and .daemonVersion and .extensionConnected' >/dev/null; then echo "Bridge connected on probe $i"; break; fi
    sleep 1
  done
  curl -fsS -H 'X-OpenCLI: 1' http://127.0.0.1:19825/status |
    jq -e '.ok and .daemonVersion and .extensionConnected and .extensionCompatRange'
  ./scripts/verify.sh --bridge
  "${host[@]}" doctor | jq -e '.ok and .data.extensionConnected and .data.connectivity.ok'
  echo "Check browser profile on pass $attempt"
  "${container[@]}" browser open --session ci https://news.ycombinator.com/ | jq -e '.ok'
  "${host[@]}" browser eval --session ci "location.hostname" | jq -e '.data == "news.ycombinator.com"'
  if [[ $attempt == 1 ]]; then
    "${container[@]}" browser eval --session ci "localStorage.setItem('openclid-ci','$marker'); true" | jq -e '.ok'
  fi
  "${host[@]}" browser eval --session ci "localStorage.getItem('openclid-ci')" |
    jq -e --arg marker "$marker" '.ok and ([.data | .. | strings] | index($marker) != null)'
  if [[ $attempt == 1 ]]; then
    wait_for_storage
    # Simulate an archive change without downloading an old release in CI.
    docker compose exec -T -u abc chrome sh -c '
      printf "%064d\n" 0 > /config/chrome-cdt-profile/.openclid-bridge.sha256'
  fi
done
