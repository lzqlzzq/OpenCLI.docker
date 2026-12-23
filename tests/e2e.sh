#!/usr/bin/env bash
# Only run on a fresh CI runner with a disposable desktop and profile volume.
set -euo pipefail
[[ ${GITHUB_ACTIONS:-} == true ]] || exit 64
host=(node_modules/.bin/opencli)
container=(docker compose exec -T chrome opencli)
marker=$(cat /proc/sys/kernel/random/uuid)

install_bridge() {
  timeout 30 docker compose exec -T chrome node --input-type=module < tests/install-bridge.mjs
  docker compose exec -T -u abc chrome sh -ec '
    export DISPLAY=:1 HOME=/config
    echo "X11 display $DISPLAY"
    sleep 2
    test -r /opt/opencli/extension/manifest.json
    dialog=$(xdotool getactivewindow)
    xdotool getwindowname "$dialog" | grep -i "extension directory"
    xdotool key ctrl+l
    sleep 0.5
    xdotool key ctrl+a
    xdotool type --delay 60 /opt/opencli/extension/
    sleep 0.5
    xdotool key Return
    sleep 2
    if [ "$(xdotool getactivewindow)" = "$dialog" ]; then
      eval "$(xdotool getwindowgeometry --shell "$dialog")"
      echo "Confirm directory selection in ${WIDTH}x${HEIGHT} dialog"
      xdotool mousemove --window "$dialog" "$((WIDTH-50))" "$((HEIGHT-25))" click 1
      sleep 2
    fi
    xdotool getactivewindow getwindowname'
}

check_registration() {
  docker compose exec -T -u abc chrome node -e '
    const fs = require("node:fs");
    const dir = "/config/chrome-cdt-profile/Default/";
    for (const name of ["Preferences", "Secure Preferences"]) {
      if (!fs.existsSync(dir + name)) continue;
      const settings = JSON.parse(fs.readFileSync(dir + name)).extensions?.settings || {};
      const match = Object.values(settings).find(e => e.path === "/opt/opencli/extension");
      if (match) {
        console.log("OpenCLI registered in", name, "disable reasons", match.disable_reasons);
        process.exit(0);
      }
    }
    process.exit(1);
  '
}

check_hn() {
  "$@" hackernews top --limit 1 -f json |
    jq -e '.ok and (.data[0].id > 0) and (.data[0].title | length > 0)'
}

for attempt in 1 2; do
  docker compose up -d --no-build --force-recreate --wait --wait-timeout 180
  ./scripts/verify.sh
  test "$(curl -sS -o /dev/null -w '%{http_code}' http://127.0.0.1:3000/)" = 401
  test "$(curl -ksS -o /dev/null -w '%{http_code}' https://127.0.0.1:3001/)" = 401
  curl -fsS http://127.0.0.1:9222/json/version | jq -e '.webSocketDebuggerUrl | startswith("ws://127.0.0.1:9222/")'
  if [[ $attempt == 1 ]]; then
    echo 'Check Hacker News from container and host'
    check_hn "${container[@]}"
    check_hn "${host[@]}"
    install_bridge
  else
    check_registration || echo "No persisted OpenCLI extension entry after restart"
  fi
  for i in {1..40}; do
    if curl -fsS -H 'X-OpenCLI: 1' http://127.0.0.1:19825/status |
      jq -e '.ok and .daemonVersion and .extensionConnected' >/dev/null; then echo "Bridge connected on probe $i"; break; fi
    sleep 1
  done
  curl -fsS -H 'X-OpenCLI: 1' http://127.0.0.1:19825/status |
    jq -e '.ok and .daemonVersion and .extensionConnected'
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
    # Chrome batches profile writes. Wait for its extension registration before recycling.
    for i in {1..30}; do
      if check_registration; then break; fi
      sleep 1
    done
    check_registration || echo "No persisted OpenCLI extension entry before restart"
  fi
done
