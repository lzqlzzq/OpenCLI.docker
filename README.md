# OpenCLI.docker

Run a persistent Chrome desktop and OpenCLI on a dedicated Linux host. Connect to the desktop over a local HTTPS connection or an SSH tunnel. Run the CLI inside the container. A fresh build has an empty browser profile and no accounts, credentials or local adapter overrides.

## Requirements

- Linux x86-64, Docker Engine, Docker Compose v2 or later, Bash and OpenSSL
- Free TCP ports 3000, 3001, 8082, 9222 and 19825 on the host
- Access to the LinuxServer container registry, nodejs.org, the npm registry and GitHub release assets during the build

**Use an isolated, trusted host.** The image retains the LinuxServer Chrome launcher's sandbox settings, including `--no-sandbox`. Host networking allows access to host services. Treat desktop access, Docker access and the profile volume as sensitive. Anyone with local access to CDP can control Chrome. Keep these ports off public networks and do not use this desktop to run untrusted experiments. Review the [LinuxServer security notes](https://docs.linuxserver.io/images/docker-chrome/) and [Docker host networking](https://docs.docker.com/engine/network/drivers/host/) before deployment.

## Start

From the project root, create a unique password. The script requires OpenSSL and refuses to replace an existing password.

```sh
./scripts/init.sh
docker compose build chrome
docker compose up -d --no-build chrome
docker compose ps
```

Wait for the health status to become `healthy`. Check the desktop and Chrome before installing the bridge.

```sh
./scripts/verify.sh
```

On the host, open **https://127.0.0.1:3001/**. For a remote Docker host, use a local SSH tunnel from your workstation, substituting your SSH destination.

```sh
ssh -N -L 127.0.0.1:3001:127.0.0.1:3001 user@docker-host
```

Open the same HTTPS address on the workstation. The image generates a self-signed certificate on the first start. Verify the destination before accepting it. The default desktop username is `opencli`. Obtain the password from the private `desktop.password` file on the Docker host. Keep this file outside source control and logs.

## Connect the browser bridge

The build downloads the [official OpenCLI v1.7.0 extension](https://github.com/jackwener/OpenCLI/releases/tag/v1.7.0) and verifies the archive checksum. No host-side extension download or browser profile import is required.

1. In the **container desktop**, open `chrome://extensions` in Chrome.
2. Enable **Developer mode**.
3. Click **Load unpacked**.
4. In the folder chooser, press Ctrl+L. Enter `/opt/opencli/extension` and click **Open**.
5. On the Docker host, run the following checks. The doctor command can start the daemon. The bridge check retries once if the extension is still disconnected.

```sh
./scripts/verify.sh --bridge
docker compose exec -T chrome opencli doctor
docker compose exec -T chrome opencli --help
```

The Docker health check covers the desktop authentication challenge, Chrome version and expected loopback ports. It can pass while the extension still needs installation. The explicit bridge check also requires a connected extension and matching 2.1.0 CLI and daemon. This historical bridge can trigger an upgrade warning and lacks command journal support. Check the outcome of a failed operation before retrying it.

## Runtime

| Item | Setting |
| --- | --- |
| Desktop | LinuxServer Chrome 147.0.7727.116-1-ls90 on X11 |
| CLI | [OpenCLI](https://github.com/jackwener/OpenCLI) 2.1.0 with Node.js 24.15.0 |
| Browser bridge | 1.7.0, manually enabled in the persistent profile |
| Desktop listeners | 127.0.0.1 on 3000 (HTTP), 3001 (HTTPS) and 8082 (Selkies) |
| Chrome DevTools Protocol | 127.0.0.1 on 9222 |
| OpenCLI daemon | Loopback on 19825, including IPv6 when available |
| Persistence | Project-scoped Docker volume `profile` at `/config` |
| Chrome profile | `/config/chrome-cdt-profile` |
| Shared memory | 1 GiB |
| Restart policy | `unless-stopped` |

The build pins the base digest and dependency hashes for reproducibility. Treat these versions as a compatibility baseline. Review security updates before use. The listener patch checks the exact upstream nginx and Selkies source hashes and fails on changes. A base upgrade requires reviewing those templates and updating the Chrome health check. The Docker build context uses an explicit file allowlist.

The OpenCLI launcher runs CLI commands as the desktop user with home directory `/config`. The legacy in-container path `/root/n/bin/opencli` points to the same launcher. Scripts that depend on private adapters or a populated profile need a separate, reviewed configuration.

## Configuration and maintenance

Compose accepts the following variables through the shell or an untracked `.env` file.

| Variable | Default | Purpose |
| --- | --- | --- |
| `DESKTOP_USER` | `opencli` | Desktop username, up to 32 letters, digits, dots, underscores or hyphens, beginning with a letter or digit |
| `PUID`, `PGID` | `1000`, `1000` | Desktop user and group IDs |
| `TZ` | `Etc/UTC` | IANA time zone |
| `PIXELFLUX_WAYLAND` | `false` | Set to `true` to request Wayland on a compatible host |
| `CHROME_PROXY_SERVER` | Empty | Optional browser proxy, for example `https://proxy.example.org:8443`. Use an HTTP, HTTPS, SOCKS4 or SOCKS5 URL with a hostname or IPv4 address and a port. Omit credentials. |
| `CHROME_PROXY_BYPASS_LIST` | Empty | Optional Chrome bypass patterns separated by semicolons. Requires a configured proxy. |

The proxy applies to Chrome only. Keep loopback traffic local. For the new browser settings to take effect, recreate the container using `docker compose up -d --force-recreate --no-build chrome`.

The password is mounted as a Compose file secret. The entrypoint accepts 24–64 alphanumeric characters and provides the value to LinuxServer initialization. Protect access to the container and its processes. To rotate it, replace the password file with a new random value and mode 0600, then run `docker compose up -d --force-recreate --no-build chrome`.

Use `docker compose down` to stop and remove the container while retaining the volume. Leave the project name unchanged when reusing a profile. Never share a profile between running containers. For recovery on a new host, start with an empty volume, load the bridge and sign in again. Keep Chrome profiles and session data out of Git and build inputs.

## Verification

Run the offline tests from the project root with Python 3.9 or later. The Compose test needs the CLI plugin and does not contact the Docker daemon.

```sh
python3 -B -m unittest discover -s tests -v
docker compose config -q
```

If startup fails, inspect `docker compose ps` and the local container logs for password validation, occupied ports or incompatible desktop settings. If the desktop works but bridge verification fails, check that the unpacked extension is enabled in the running Chrome profile, then run `opencli doctor` inside the container. Keep diagnostic output private.
