#!/bin/sh
set -eu

exec supergateway \
  --stdio "chrome-devtools-mcp --no-usage-statistics --user-data-dir=/data/chrome" \
  --outputTransport streamableHttp \
  --stateful \
  --streamableHttpPath /mcp \
  --healthEndpoint /healthz \
  --port 8080 \
  --host 0.0.0.0 \
  --apiKeyFile /run/secrets/mcp-api-key
