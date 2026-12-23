# OpenCLId

[![CI](https://github.com/lzqlzzq/OpenCLId/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/lzqlzzq/OpenCLId/actions/workflows/ci.yml)

OpenCLId runs a persistent Chrome desktop in Docker Compose using the published `linux/amd64` image on [Docker Hub](https://hub.docker.com/r/lzqlzzzq/openclid) (`docker.io/lzqlzzzq/openclid:latest`). Open the desktop in a browser, control the same session with OpenCLI, or connect a Chrome DevTools Protocol (CDP) client.

Docker publishes all four ports on `127.0.0.1` by default. The desktop password protects only the Selkies desktop (`3000`, `3001`). CDP (`9222`) and OpenCLI (`19825`) have no auth and give full browser control. Restrict access to trusted clients, including Compose network containers. Chrome keeps the LinuxServer `--no-sandbox` flag, so review the [LinuxServer security notes](https://docs.linuxserver.io/images/docker-chrome/).

A fresh `profile` volume gives an empty Chrome profile with no accounts, credentials, or adapter overrides. Upgrading, rebuilding, or recreating against an existing `profile` volume preserves it.

## Requirements

- Linux `amd64`, Docker Engine, Docker Compose v2.23.1+ for [inline HAProxy configuration](https://docs.docker.com/reference/compose-file/configs/), Bash, OpenSSL, and `curl`
- Free host TCP ports `3000`, `3001`, `9222`, and `19825` on the bind address
- Outbound HTTPS access to Docker Hub (`docker.io`) to pull `docker.io/lzqlzzzq/openclid:latest` and the pinned `haproxy` image
- Optional host Node.js `>=20.18.1`, `npm` (per `package-lock.json`), and HTTPS access to `registry.npmjs.org` for the host `opencli` CLI
- Building from source additionally requires outbound HTTPS access to `lscr.io`, Debian repos, `registry.npmjs.org`, and GitHub Releases

## Quick start

Run from the repository root on a fresh Linux `amd64` host. Compose pulls the published image directly. For a minimal deployment, copy [compose.yaml](compose.yaml), [scripts/init.sh](scripts/init.sh), and [scripts/verify.sh](scripts/verify.sh) with their relative paths and executable permissions.

```bash
./scripts/init.sh
docker compose up -d --wait
docker compose ps
./scripts/verify.sh --bridge
```

`./scripts/init.sh` creates `desktop.password` (48 random hex chars, mode `0600`) and refuses to overwrite it. Keep it out of Git and logs. To pin a published version or digest, set `OPENCLID_IMAGE` as described in [Docker Hub releases](#docker-hub-releases). To build locally instead, see [Build from source](#build-from-source).

Both containers should report `healthy`, though health checks pass even when the extension is disconnected. `./scripts/verify.sh --bridge` checks Compose config, desktop `401` auth, Chrome CDP, matching CLI and daemon versions, a connected extension (retrying once after 5 seconds), and both HAProxy routes.

## Desktop login and SSH tunnel

On the Docker host, open `https://127.0.0.1:3001/`.

From a remote workstation, tunnel desktop HTTPS (`3001`), CDP (`9222`), and OpenCLI (`19825`) to loopback, substituting `user@docker-host`.

```bash
ssh -NT -o ExitOnForwardFailure=yes \
  -L 127.0.0.1:3001:127.0.0.1:3001 \
  -L 127.0.0.1:9222:127.0.0.1:9222 \
  -L 127.0.0.1:19825:127.0.0.1:19825 \
  user@docker-host
```

Keep the SSH session open. This command assumes the default `BIND_ADDRESS` on the Docker host. If you bind to a specific interface, use its address as the destination in each `-L` rule. SSH exits if a local port is busy. You can remap local ports `3001` and `9222`, but the OpenCLI client requires `127.0.0.1:19825`.

Open **https://127.0.0.1:3001/** on the workstation. Verify the host before accepting the self-signed certificate. Sign in as `DESKTOP_USER` (default `opencli`) with the password from `desktop.password` on the Docker host. Local workstation processes can reach forwarded ports `9222` and `19825` without authentication.

## OpenCLI examples

`hackernews top` fetches public data directly without Chrome or the extension. To test the bridge, use `browser open` and `browser eval` in the same session. The final `eval` command should return JSON with `ok` set to `true` and `data` equal to `"news.ycombinator.com"`.

### Run inside the container

Run these commands on the Docker host. The container runs OpenCLI as `abc` with `HOME=/config`.

```bash
docker compose exec -T chrome opencli doctor
docker compose exec -T chrome opencli hackernews top --limit 1 -f json
docker compose exec -T chrome opencli browser open --session demo https://news.ycombinator.com/
docker compose exec -T chrome opencli browser eval --session demo "location.hostname"
```

### Run on the host or workstation

Run these commands from a matching checkout on the Docker host or on the workstation with the SSH tunnel open. The client connects to `127.0.0.1:19825`.

```bash
npm ci --ignore-scripts --omit=dev --no-audit --no-fund
./node_modules/.bin/opencli doctor
./node_modules/.bin/opencli hackernews top --limit 1 -f json
./node_modules/.bin/opencli browser open --session demo https://news.ycombinator.com/
./node_modules/.bin/opencli browser eval --session demo "location.hostname"
```

## Ports, routing, and security

Docker publishes the four ports on `chrome`. The HAProxy sidecar shares the Chrome network namespace (`network_mode: service:chrome`). It forwards TCP to the two loopback services. Selkies serves the desktop directly.

| Host | Container | Route |
| --- | --- | --- |
| `3000` | `3000` | Selkies desktop HTTP (Basic auth) |
| `3001` | `3001` | Selkies desktop HTTPS (Basic auth, self-signed TLS) |
| `9222` | `19222` | HAProxy TCP to CDP `127.0.0.1:9222` (no auth) |
| `19825` | `29825` | HAProxy TCP to OpenCLI `127.0.0.1:19825` (no auth) |

Probe published CDP and OpenCLI routes on host loopback.

```bash
curl -fsS http://127.0.0.1:9222/json/version
curl -fsS http://127.0.0.1:19825/ping
curl -fsS -H 'X-OpenCLI: 1' http://127.0.0.1:19825/status
```

Compose mounts `desktop.password` as a secret. The entrypoint validates `DESKTOP_USER` and 24 to 64 ASCII alphanumeric characters in `desktop.password` for Selkies Basic auth. Protect host and container access.

A non-loopback `BIND_ADDRESS` exposes unauthenticated CDP and OpenCLI ports plus HTTP `3000`. HAProxy does not rewrite headers, so use an IP or `localhost` for CDP, or an L7 proxy for Chrome `Host` checks and WebSocket discovery.

## Profile, extensions, and upgrades

The project-scoped `profile` volume mounts at `/config` and stores Chrome state at `/config/chrome-cdt-profile`. Keep the same Compose project name across upgrades, never share a profile between running containers, and stop any older host-network stack first while retaining the project name, `profile` volume, and `desktop.password`.

The build downloads the pinned extension from [OpenCLI Releases](https://github.com/jackwener/OpenCLI/releases), verifies its SHA-256 checksum, and unpacks it into `/opt/opencli/extension`. Before desktop startup, OpenCLId compares the image and profile checksums.

- On a fresh profile, OpenCLId loads the extension on a temporary X display and records the checksum after Chrome saves the registration.
- On an existing profile, OpenCLId reloads the enabled extension if the checksum changed or the profile has no checksum. Disabled or removed extensions stay untouched.
- If the checksums match, OpenCLId skips setup.

To upgrade to the latest published image while preserving the `profile` volume, update your checkout first if needed, then pull and recreate both containers.

```bash
docker compose up -d --pull always --force-recreate --wait
./scripts/verify.sh --bridge
```

If you set `OPENCLID_IMAGE` to a pinned version or digest, update `OPENCLID_IMAGE` before running those commands. For a locally built image, rebuild and recreate without `--pull always` as shown in [Build from source](#build-from-source).

Stop and remove containers while keeping `profile`.

```bash
docker compose down
```

## Recovery

If extension reload fails, the desktop still starts. Recreate both services and verify the bridge, or click **Reload** on the OpenCLI card at `chrome://extensions`.

```bash
docker compose up -d --force-recreate --wait
./scripts/verify.sh --bridge
```

If automatic install fails or an existing profile lacks the extension, install it manually.

1. Open `chrome://extensions` in the container desktop Chrome.
2. Enable **Developer mode**.
3. Click **Load unpacked**.
4. Press `Ctrl+L` in the folder chooser.
5. Enter `/opt/opencli/extension`.
6. Click **Open**.
7. Run `./scripts/verify.sh --bridge` on the host.

For startup failures, check `docker compose ps` and `docker compose logs chrome proxy` for exit `64` validation errors, busy ports, or Wayland issues. If containers are healthy while `--bridge` fails, confirm the extension is enabled at `chrome://extensions` and run `docker compose exec -T chrome opencli doctor`. Check failed browser actions before retrying and keep logs private. On a new host, run `./scripts/init.sh`, start with an empty `profile` volume, verify with `--bridge`, and sign in again. Keep profiles, `.env`, and `desktop.password` out of Git and build inputs.

## Configuration and maintenance

Set variables in the shell or an untracked `.env` file.

| Variable | Default | Purpose |
| --- | --- | --- |
| `OPENCLID_IMAGE` | `docker.io/lzqlzzzq/openclid:latest` | Optional image override for a published version tag, digest, or local build such as `openclid:local`. |
| `BIND_ADDRESS` | `127.0.0.1` | Host IPv4 bind address for all four ports. |
| `DESKTOP_USER` | `opencli` | Desktop username (1 to 32 ASCII letters, digits, `.`, `_`, or `-`, starting with a letter or digit). |
| `PUID`, `PGID` | `1000`, `1000` | UID and GID for `abc`. |
| `TZ` | `Etc/UTC` | IANA time zone. |
| `PIXELFLUX_WAYLAND` | `false` | Set `true` for Wayland Chrome on a compatible host. |
| `CHROME_PROXY_SERVER` | Empty | Chrome-only `http`, `https`, `socks4`, or `socks5` proxy URL with host or IPv4 and port `1` to `65535`, no credentials. |
| `CHROME_PROXY_BYPASS_LIST` | Empty | Semicolon-separated Chrome bypass patterns. Requires `CHROME_PROXY_SERVER`. Keep loopback local. |

Proxy settings apply to Chrome only. Recreate both services with `docker compose up -d --force-recreate --wait` after changes. To rotate the desktop password, prepare a fresh random 24 to 64 character ASCII alphanumeric file with mode `0600`, replace `desktop.password`, and recreate both services.

## Releases, dependencies, and tests

### Docker Hub releases

Published `linux/amd64` images are hosted on [Docker Hub](https://hub.docker.com/r/lzqlzzzq/openclid) (`docker.io/lzqlzzzq/openclid`). `.github/workflows/ci.yml` tests the locally built image and publishes it using variable `DOCKERHUB_USERNAME` and secret `DOCKERHUB_TOKEN`. Current `main` publishes `latest`, `vX.Y.Z` tags publish `X.Y.Z` only, and PRs or other branches run checks only.

To pin an image, set `OPENCLID_IMAGE` in the shell or `.env`. Use a published tag or digest from [Docker Hub tags](https://hub.docker.com/r/lzqlzzzq/openclid/tags), in the form `docker.io/lzqlzzzq/openclid:X.Y.Z` or `docker.io/lzqlzzzq/openclid@sha256:<digest>`.

### Build from source

Use a full checkout. Run `./scripts/init.sh` once if you do not yet have `desktop.password`. Build locally and set `OPENCLID_IMAGE` to run your local image. Omit `--pull always` because `openclid:local` exists only on your Docker host.

```bash
docker build -t openclid:local .
export OPENCLID_IMAGE=openclid:local
docker compose up -d --force-recreate --wait
./scripts/verify.sh --bridge
```

### Dependency updates

If Renovate is enabled, `renovate.json` schedules weekly Monday UTC updates, leaves merges to maintainers, enables lockfile maintenance, pins Docker digests, and excludes the published `docker.io/lzqlzzzq/openclid` self image so `compose.yaml` stays on `latest`. It tracks npm, base and sidecar Docker images, GitHub Actions, and `BRIDGE_ASSET` plus `BRIDGE_SHA256` together in `Dockerfile`. Review the manifest and run `./scripts/verify.sh --bridge` after upgrades because release tags and extension versions can differ.

### Tests

Run offline tests with Python 3.9+ and the Docker Compose CLI plugin (no Docker daemon needed).

```bash
python3 -B -m unittest discover -s tests -v
docker compose config -q
```

In CI, `.github/workflows/ci.yml` builds `openclid:local` with `docker build -t openclid:local .` and runs `tests/e2e.sh` with `OPENCLID_IMAGE=openclid:local` on a disposable runner (`GITHUB_ACTIONS=true`). This tests the locally built image for desktop auth, CDP, host and container clients, first-run install, reload on a simulated digest change, unchanged skip, and `localStorage` persistence before `docker compose down -v`.
