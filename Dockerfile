FROM node:26.15.1-bookworm-slim@sha256:91800df00693b328158b9ed5ed77eb28d63afdba500fed37789eed57dc17e214 AS cli
WORKDIR /opt/opencli
COPY --chmod=0644 package.json package-lock.json ./
RUN npm ci --ignore-scripts --omit=dev --no-audit --no-fund \
    && test -x node_modules/.bin/opencli \
    && test -f node_modules/@jackwener/opencli/dist/src/daemon.js

FROM lscr.io/linuxserver/chrome:159.0.8154.112-1-ls147@sha256:cb9065d8f1b9cb0f461af65cade09a0cea8ef135ff6529530521d2607a2e47d7

# The desktop now bundles a private X server. First-run setup needs its own display.
RUN apt-get -o Acquire::Retries=3 -o Dir::Etc::sourceparts=- update \
    && DEBIAN_FRONTEND=noninteractive apt-get -o Dir::Etc::sourceparts=- install -y --no-install-recommends \
       openbox xauth xdotool xvfb \
    && rm -rf /var/lib/apt/lists/*

# The release tag and the extension manifest version can differ.
ARG BRIDGE_ASSET=v2.2.0/opencli-extension-v1.0.29.zip
ARG BRIDGE_SHA256=9c6373c2f3c54643f384eb5d822b0dfb10dd0e87cc3887415d9fd8ab4ebf739c
RUN set -eu; \
    mkdir -p /opt/opencli; cd /opt/opencli; \
    curl --fail --location --proto '=https' --retry 3 --max-time 120 \
      "https://github.com/jackwener/OpenCLI/releases/download/${BRIDGE_ASSET}" -o bridge.zip; \
    echo "$BRIDGE_SHA256  bridge.zip" | sha256sum -c -; \
    /usr/bin/python3 -I -B -m zipfile -e bridge.zip extension; \
    printf '%s\n' "$BRIDGE_SHA256" > bridge.sha256; \
    rm bridge.zip

COPY --from=cli /usr/local/bin/node /usr/local/bin/node
COPY --from=cli /opt/opencli /opt/opencli
RUN cd /opt/opencli && node -e "if (!require('./extension/manifest.json').version) process.exit(1)" \
    && node_modules/.bin/opencli --version \
    && google-chrome --product-version > chrome.version

COPY --chmod=0755 docker/runtime/entrypoint docker/runtime/autostart /opt/opencli/
COPY --chmod=0644 docker/runtime/healthcheck.py docker/runtime/install-bridge.mjs /opt/opencli/
COPY --chmod=0755 docker/runtime/opencli /usr/local/bin/opencli
COPY --chmod=0755 docker/runtime/daemon /custom-services.d/opencli
COPY --chmod=0755 docker/runtime/first-start /custom-cont-init.d/opencli
RUN install -m 0755 /opt/opencli/autostart /defaults/autostart_wayland \
    && install -m 0755 /opt/opencli/autostart /defaults/autostart

ENTRYPOINT ["/opt/opencli/entrypoint"]
HEALTHCHECK --interval=30s --timeout=10s --start-period=90s --retries=3 \
  CMD ["/usr/bin/python3", "-I", "-B", "/opt/opencli/healthcheck.py"]
