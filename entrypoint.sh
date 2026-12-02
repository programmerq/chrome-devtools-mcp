#!/bin/bash
set -euo pipefail

CHROME_BIN="${CHROME_BIN:-google-chrome}"
CHROME_SANDBOX="${CHROME_SANDBOX:-true}"
PROFILE_DIR=/data/chrome
DEBUG_PORT=9222
BROWSER_URL="http://127.0.0.1:${DEBUG_PORT}"

mkdir -p "$PROFILE_DIR"

# A pod that was killed leaves these behind, and its replacement has a
# different hostname, so Chrome would refuse to open the profile.
rm -f "$PROFILE_DIR"/SingletonLock "$PROFILE_DIR"/SingletonSocket "$PROFILE_DIR"/SingletonCookie

sandbox_args=()
if [ "$CHROME_SANDBOX" = "true" ]; then
  # Chrome builds its sandbox from user namespaces, which the default
  # container seccomp profile blocks.
  if ! unshare --user true 2>/dev/null; then
    echo "entrypoint: Chrome's sandbox needs user namespaces, which this container can't create." >&2
    echo "entrypoint: run the pod with a seccomp profile that allows them (e.g. Unconfined), or set CHROME_SANDBOX=false." >&2
    exit 1
  fi
else
  echo "entrypoint: CHROME_SANDBOX=false, running Chrome without its sandbox" >&2
  sandbox_args=(--no-sandbox)
fi

# supergateway starts one chrome-devtools-mcp per MCP session. They all attach
# to this one browser instead of each launching Chrome on the same profile.
"$CHROME_BIN" \
  --headless \
  "${sandbox_args[@]}" \
  --disable-dev-shm-usage \
  --no-first-run \
  --no-default-browser-check \
  --user-data-dir="$PROFILE_DIR" \
  --remote-debugging-address=127.0.0.1 \
  --remote-debugging-port="$DEBUG_PORT" \
  about:blank &
chrome_pid=$!

ready=0
for _ in $(seq 1 60); do
  if curl -fsS "${BROWSER_URL}/json/version" >/dev/null 2>&1; then
    ready=1
    break
  fi
  if ! kill -0 "$chrome_pid" 2>/dev/null; then
    echo "entrypoint: Chrome exited during startup" >&2
    exit 1
  fi
  sleep 1
done
if [ "$ready" -ne 1 ]; then
  echo "entrypoint: Chrome did not open its DevTools port within 60s" >&2
  exit 1
fi

supergateway \
  --stdio "chrome-devtools-mcp --no-usage-statistics --browser-url=${BROWSER_URL}" \
  --outputTransport streamableHttp \
  --stateful \
  --streamableHttpPath /mcp \
  --healthEndpoint /healthz \
  --port 8081 \
  --host 127.0.0.1 &
gateway_pid=$!

LISTEN_PORT=8080 UPSTREAM_PORT=8081 node /opt/teleport-auth/teleport-auth.mjs &
auth_pid=$!

stopping=0
trap 'stopping=1; kill -TERM "$auth_pid" "$gateway_pid" "$chrome_pid" 2>/dev/null || true' TERM INT

# Exit when any process stops, so the container restarts as a whole.
status=0
wait -n "$chrome_pid" "$gateway_pid" "$auth_pid" || status=$?
kill -TERM "$auth_pid" "$gateway_pid" "$chrome_pid" 2>/dev/null || true
wait || true
if [ "$stopping" -eq 1 ]; then
  exit 0
fi
exit "$status"
