FROM lscr.io/linuxserver/chrome:147.0.7727.116-1-ls90@sha256:c8f38d381285ca4f0bbd9c9c9becbbe4f9aeab870a4bc7021567dd32a011a706

# Guard both upstream listener templates before any runtime configuration.
COPY scripts/loopback.sh /opt/opencli/loopback.sh
RUN bash /opt/opencli/loopback.sh

COPY package.json package-lock.json /opt/opencli/
RUN set -eu; \
    cd /opt/opencli; \
    curl --fail --location --proto '=https' --retry 3 --max-time 240 \
      https://nodejs.org/dist/v24.15.0/node-v24.15.0-linux-x64.tar.gz -o node.tar.gz; \
    echo '44836872d9aec49f1e6b52a9a922872db9a2b02d235a616a5681b6a85fec8d89  node.tar.gz' | sha256sum -c -; \
    tar -xzf node.tar.gz --strip-components=1 -C /opt/opencli; \
    rm node.tar.gz; \
    ln -s /opt/opencli/bin/node /usr/local/bin/node; \
    test "$(node --version)" = v24.15.0; \
    /opt/opencli/bin/npm ci --ignore-scripts --omit=dev --no-audit --no-fund --cache=/tmp/npm-opencli; \
    rm -rf /tmp/npm-opencli; \
    test -x /opt/opencli/node_modules/.bin/opencli

# Chrome loads the unpacked bridge through its extensions UI on first use.
RUN set -eu; \
    cd /opt/opencli; \
    curl --fail --location --proto '=https' --retry 3 --max-time 120 \
      https://github.com/jackwener/OpenCLI/releases/download/v1.7.0/opencli-extension.zip -o bridge.zip; \
    echo '5b258447c13a6153ce86803b57fd4e40093d89a22fea1c63c2d9e353bf6aa146  bridge.zip' | sha256sum -c -; \
    /usr/bin/python3 -I -B -m zipfile -e bridge.zip extension; \
    rm bridge.zip; \
    node -e "if(require('./extension/manifest.json').version !== '1.7.0') process.exit(1)"

COPY scripts/entrypoint scripts/autostart scripts/check.py /opt/opencli/
COPY scripts/opencli /usr/local/bin/opencli
RUN set -eu; \
    chmod 0755 /opt/opencli/entrypoint /opt/opencli/autostart /usr/local/bin/opencli; \
    chmod 0644 /opt/opencli/check.py; \
    mkdir -p /root/n/bin; \
    ln -s /usr/local/bin/opencli /root/n/bin/opencli; \
    install -m 0755 /opt/opencli/autostart /defaults/autostart_wayland; \
    install -m 0755 /opt/opencli/autostart /defaults/autostart

ENTRYPOINT ["/opt/opencli/entrypoint"]
HEALTHCHECK --interval=30s --timeout=10s --start-period=90s --retries=3 \
  CMD ["/usr/bin/python3", "-I", "-B", "/opt/opencli/check.py"]
