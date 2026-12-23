# OpenCLId

Run a persistent Chrome desktop and OpenCLI on a dedicated Linux host. Connect to the desktop over a local HTTPS connection or an SSH tunnel. Run the CLI inside the container. A fresh build has an empty browser profile and no accounts, credentials or local adapter overrides.

## Requirements

- Linux x86-64, Docker Engine, Docker Compose v2.17 or later, Bash and OpenSSL
- Free TCP ports 3000, 3001, 9222 and 19825 on the host
- Access to the LinuxServer container registry, Docker Hub, Debian package repositories, the npm registry and GitHub release assets during the build

Compose publishes ports on host loopback by default. The desktop password protects the desktop only. CDP and the OpenCLI daemon give clients control of the browser. Restrict access to trusted clients, including containers on the Compose network. The image retains the LinuxServer Chrome launcher's `--no-sandbox` setting. See the [LinuxServer security notes](https://docs.linuxserver.io/images/docker-chrome/).

If you upgrade from the host-network deployment, stop the old stack before you start this one. Keep the same Compose project name, profile volume and password file. Do not run two containers against the same profile.

## Start

From the project root, create a unique password. The script requires OpenSSL and refuses to replace an existing password.

```sh
./scripts/init.sh
docker compose build chrome
docker compose up -d --no-build --wait
docker compose ps
```

Check desktop readiness and the live browser bridge.

```sh
./scripts/verify.sh --bridge
```

On the host, open **https://127.0.0.1:3001/**. For a remote Docker host, use a local SSH tunnel from your workstation, substituting your SSH destination.

```sh
ssh -N -L 127.0.0.1:3001:127.0.0.1:3001 user@docker-host
```

Open the same HTTPS address on the workstation. The image generates a self-signed certificate on the first start. Verify the destination before accepting it. The default desktop username is `opencli`. Obtain the password from the private `desktop.password` file on the Docker host. Keep this file outside source control and logs.

## Browser bridge setup

The build downloads the extension from the [OpenCLI release](https://github.com/jackwener/OpenCLI/releases) pinned in the Dockerfile and verifies the archive checksum. On first startup, OpenCLId loads the unpacked extension in a temporary X display before it starts the desktop. It waits for Chrome to save the registration in the profile volume. OpenCLId records the archive SHA256 in the profile.

When a new image ships a different extension archive, OpenCLId reloads the enabled unpacked extension before the desktop starts. Profiles created before checksum tracking get one reload. An unchanged archive skips setup. OpenCLId leaves disabled or removed extensions alone.

If a reload fails, restart the container to retry or use **Reload** on the OpenCLI card at `chrome://extensions`. If automatic installation fails, the desktop remains available. To install the extension manually or add it to an existing profile, follow these steps.

1. In the **container desktop**, open `chrome://extensions` in Chrome.
2. Enable **Developer mode**.
3. Click **Load unpacked**.
4. In the folder chooser, press Ctrl+L. Enter `/opt/opencli/extension` and click **Open**.
5. On the Docker host, run the following checks. The bridge check retries once if the extension is still disconnected.

```sh
./scripts/verify.sh --bridge
docker compose exec -T chrome opencli doctor
docker compose exec -T chrome opencli --help
```

The Chrome container checks the desktop authentication challenge, Chrome version and daemon version. The proxy checks both TCP routes. Both containers can be healthy while the extension is disconnected. The explicit bridge check also requires a connected extension and matching CLI and daemon versions. Check the outcome of a failed browser operation before retrying it.

## Runtime

Compose uses a bridge network. The HAProxy sidecar shares the Chrome container's network namespace. LinuxServer serves the desktop directly. Selkies serves HTTP and HTTPS on ports 3000 and 3001. The s6 supervisor runs the OpenCLI daemon as the desktop user.

| Host TCP port | Container TCP port | Destination |
| --- | --- | --- |
| 3000 | 3000 | Desktop HTTP |
| 3001 | 3001 | Desktop HTTPS |
| 9222 | 19222 | HAProxy to Chrome CDP on 127.0.0.1:9222 |
| 19825 | 29825 | HAProxy to OpenCLI on 127.0.0.1:19825 |

To check the published routes with the default bind address, run these commands on the host.

```sh
curl -fsS http://127.0.0.1:9222/json/version
curl -fsS http://127.0.0.1:19825/ping
```

HAProxy forwards TCP without rewriting HTTP or WebSocket headers. Use an IP address for CDP. If you use a domain name, configure your L7 proxy for Chrome's Host checks and WebSocket discovery. The OpenCLI client uses a fixed local daemon address. Publishing its API does not add a remote host option to the CLI.

The launcher runs CLI commands as the desktop user with home directory `/config`. The project-scoped `profile` volume stores the Chrome profile at `/config/chrome-cdt-profile`.

## Configuration and maintenance

Compose accepts the following variables through the shell or an untracked `.env` file.

| Variable | Default | Purpose |
| --- | --- | --- |
| `BIND_ADDRESS` | `127.0.0.1` | Host IPv4 address for all four ports. Set a specific interface address for external clients or `0.0.0.0` for all IPv4 interfaces. |
| `DESKTOP_USER` | `opencli` | Desktop username, up to 32 letters, digits, dots, underscores or hyphens, beginning with a letter or digit |
| `PUID`, `PGID` | `1000`, `1000` | Desktop user and group IDs |
| `TZ` | `Etc/UTC` | IANA time zone |
| `PIXELFLUX_WAYLAND` | `false` | Set to `true` to request Wayland on a compatible host |
| `CHROME_PROXY_SERVER` | Empty | Optional browser proxy, for example `https://proxy.example.org:8443`. Use an HTTP, HTTPS, SOCKS4 or SOCKS5 URL with a hostname or IPv4 address and a port. Omit credentials. |
| `CHROME_PROXY_BYPASS_LIST` | Empty | Optional Chrome bypass patterns separated by semicolons. Requires a configured proxy. |

The proxy applies to Chrome only. Keep loopback traffic local. For the new browser settings to take effect, recreate both containers using `docker compose up -d --force-recreate --no-build --wait`.

The LinuxServer image uses Selkies HTTP Basic authentication for the desktop. OpenCLId enables it by passing the desktop credentials to LinuxServer. Compose mounts the password as a file secret. The entrypoint accepts 24–64 alphanumeric characters and provides the value to LinuxServer initialization. Protect access to the container and its processes. To rotate it, replace the password file with a new random value and mode 0600, then run `docker compose up -d --force-recreate --no-build --wait`.

Use `docker compose down` to stop and remove both containers while retaining the volume. Leave the project name unchanged when reusing a profile. Never share a profile between running containers. For recovery on a new host, start with an empty volume, verify the bridge and sign in again. Keep Chrome profiles and session data out of Git and build inputs.

## Docker Hub releases

GitHub Actions publishes the tested Linux x86-64 image to `docker.io/<username>/openclid`. Set the repository variable `DOCKERHUB_USERNAME` to the Docker Hub username. Store a token with write access in the repository secret `DOCKERHUB_TOKEN`.

Pushes to the current tip of `main` publish `latest`. A Git tag such as `v1.2.3` publishes only `1.2.3`. Manual CI runs follow the same rules. Pull requests and other branches run checks only.

To use a published image, replace `docker compose build chrome` in the startup steps with these commands. Set `DOCKERHUB_USERNAME` in your shell first.

```sh
image="docker.io/${DOCKERHUB_USERNAME:?}/openclid:latest"
docker pull "$image"
docker tag "$image" openclid:local
```

## Dependency updates

Enable Renovate for this repository. The configuration schedules weekly updates on Mondays in UTC and leaves merges to maintainers. It tracks npm, Docker images, GitHub Actions and the extension release tag and SHA256 together. Review the extension manifest and run the manual bridge check after an upgrade. A release tag can differ from its extension version.

## Verification

Run the offline tests from the project root with Python 3.9 or later. The Compose test needs the CLI plugin and does not contact the Docker daemon.

```sh
python3 -B -m unittest discover -s tests -v
docker compose config -q
```

If startup fails, inspect `docker compose ps` and the local container logs for password validation, occupied ports or incompatible desktop settings. If the desktop works but bridge verification fails, check that the unpacked extension is enabled in the running Chrome profile, then run `opencli doctor` inside the container. Keep diagnostic output private.
