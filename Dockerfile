FROM node:22-bookworm-slim

ARG CHROME_DEVTOOLS_MCP_VERSION
ARG SUPERGATEWAY_VERSION

RUN test -n "$CHROME_DEVTOOLS_MCP_VERSION" && \
    test -n "$SUPERGATEWAY_VERSION"

# Install Google Chrome Stable from Google's signed apt repository.
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      gnupg \
      tini \
    && install -d -m 0755 /etc/apt/keyrings \
    && curl -fsSL https://dl.google.com/linux/linux_signing_key.pub \
       | gpg --dearmor -o /etc/apt/keyrings/google-chrome.gpg \
    && chmod 0644 /etc/apt/keyrings/google-chrome.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main" \
       > /etc/apt/sources.list.d/google-chrome.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends google-chrome-stable \
    && rm -rf /var/lib/apt/lists/*

RUN npm install --global \
      "chrome-devtools-mcp@${CHROME_DEVTOOLS_MCP_VERSION}" \
      "supergateway@${SUPERGATEWAY_VERSION}" \
    && npm cache clean --force

ARG JOSE_VERSION=6.2.19

COPY teleport-auth.mjs /opt/teleport-auth/teleport-auth.mjs

RUN npm install --prefix /opt/teleport-auth --no-save "jose@${JOSE_VERSION}" \
    && npm cache clean --force

RUN groupadd --gid 10001 browser \
    && useradd --uid 10001 --gid 10001 --create-home --home-dir /home/browser browser \
    && install -d -o browser -g browser /data/chrome

ENV HOME=/home/browser \
    CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS=1 \
    CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS=1 \
    CI=1

COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

USER 10001:10001

WORKDIR /home/browser

EXPOSE 8080

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
