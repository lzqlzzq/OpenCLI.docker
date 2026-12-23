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
  curl -fsS http://127.0.0.1:9222/json/list | jq '[.[].type]'
  docker compose exec -T -u abc chrome node -e '
    const fs = require("node:fs");
    const file = "/config/chrome-cdt-profile/Default/Secure Preferences";
    if (fs.existsSync(file)) console.log("Extension registered:", fs.readFileSync(file,"utf8").includes("/opt/opencli/extension"));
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
  fi
  for i in {1..30}; do
    if curl -fsS -H 'X-OpenCLI: 1' http://127.0.0.1:19825/status |
      jq -e '.ok and .daemonVersion and .extensionConnected' >/dev/null; then break; fi
    sleep 1
  done
  curl -fsS -H 'X-OpenCLI: 1' http://127.0.0.1:19825/status |
    jq -e '{daemonVersion,extensionConnected,extensionVersion} | debug | .extensionConnected'
  ./scripts/verify.sh --bridge
  "${host[@]}" doctor | jq -e '.ok and .data.extensionConnected and .data.connectivity.ok'
  echo "Check browser profile on pass $attempt"
  "${container[@]}" browser open --session ci https://news.ycombinator.com/ | jq -e '.ok'
  if [[ $attempt == 1 ]]; then
    "${container[@]}" browser eval --session ci "localStorage.setItem('openclid-ci','$marker'); true" | jq -e '.ok'
  fi
  "${host[@]}" browser eval --session ci "localStorage.getItem('openclid-ci')" |
    jq -e --arg marker "$marker" '.ok and ([.data | .. | strings] | index($marker) != null)'
done
