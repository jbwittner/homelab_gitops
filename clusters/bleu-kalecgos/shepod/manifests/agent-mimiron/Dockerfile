FROM ghcr.io/jbwittner/shepod-agent:main-20261227144527-d93b29f@sha256:b065e623d0866f1ebdb153155f1d21348d18d92868f41aede60d77c8c5ea9d97
USER root
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/browsers
RUN apt-get update \
 && apt-get install -y --no-install-recommends docker-cli docker-compose docker-buildx \
    build-essential python3 curl jq ripgrep unzip postgresql-client redis-tools \
 && corepack enable pnpm yarn \
 && npm install -g playwright@1.66.0 \
 && playwright install --with-deps chromium \
 && chmod -R a+rX /opt/browsers \
 && rm -rf /var/lib/apt/lists/* \
 && docker compose version && docker buildx version
COPY --chmod=755 gh /usr/local/bin/gh
COPY gitconfig /etc/gitconfig
USER 1000:1000
# L'image de base sonde 8082, réservé ici au projet en développement.
HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:' + process.env.SHEPOD_HTTP_PORT + '/livez').then(r => process.exit(r.ok ? 0 : 1), () => process.exit(1))"]
