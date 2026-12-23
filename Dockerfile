FROM node:24.15.0-bookworm-slim@sha256:4e6b70dd6cbfc88c8157ba19aa3d9f9cce6ba4703576d55459e45efcbc9c5f5d AS cli
WORKDIR /opt/opencli
COPY --chmod=0644 package.json package-lock.json ./
RUN npm ci --ignore-scripts --omit=dev --no-audit --no-fund \
    && test -x node_modules/.bin/opencli \
    && test -f node_modules/@jackwener/opencli/dist/src/daemon.js

FROM lscr.io/linuxserver/chrome:147.0.7727.116-1-ls90@sha256:c8f38d381285ca4f0bbd9c9c9becbbe4f9aeab870a4bc7021567dd32a011a706

# The release tag and the extension manifest version can differ.
ARG BRIDGE_ASSET=v1.7.0/opencli-extension.zip
ARG BRIDGE_SHA256=5b258447c13a6153ce86803b57fd4e40093d89a22fea1c63c2d9e353bf6aa146
RUN set -eu; \
    mkdir -p /opt/opencli; cd /opt/opencli; \
    curl --fail --location --proto '=https' --retry 3 --max-time 120 \
      "https://github.com/jackwener/OpenCLI/releases/download/${BRIDGE_ASSET}" -o bridge.zip; \
    echo "$BRIDGE_SHA256  bridge.zip" | sha256sum -c -; \
    /usr/bin/python3 -I -B -m zipfile -e bridge.zip extension; \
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
