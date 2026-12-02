// Accepts only requests carrying a valid Teleport-Jwt-Assertion, which
// Teleport's Application Service adds to every request it proxies to an MCP
// server, and forwards them to supergateway on loopback.
import http from 'node:http';
import { createRemoteJWKSet, decodeJwt, jwtVerify } from 'jose';

const required = (name) => {
  const value = process.env[name];
  if (!value) {
    console.error(`teleport-auth: ${name} is required`);
    process.exit(1);
  }
  return value;
};

const proxyUrl = required('TELEPORT_PROXY_URL').replace(/\/+$/, '');
const audience = required('TELEPORT_APP_URI')
  .split(',')
  .map((uri) => uri.trim())
  .filter(Boolean);
const listenPort = Number(process.env.LISTEN_PORT ?? 8080);
const upstreamPort = Number(process.env.UPSTREAM_PORT ?? 8081);
const unauthenticatedPaths = new Set(['/healthz']);

let issuer = process.env.TELEPORT_CLUSTER_NAME;
if (!issuer) {
  try {
    const res = await fetch(`${proxyUrl}/webapi/find`);
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    issuer = (await res.json()).cluster_name;
    if (!issuer) throw new Error('no cluster_name in response');
  } catch (err) {
    console.error(`teleport-auth: cannot read the cluster name from ${proxyUrl}/webapi/find: ${err.message}`);
    process.exit(1);
  }
}

const jwks = createRemoteJWKSet(new URL(`${proxyUrl}/.well-known/jwks.json`));

const hopByHop = new Set([
  'connection',
  'keep-alive',
  'proxy-connection',
  'transfer-encoding',
  'upgrade',
  'te',
  'trailer',
]);

const withoutHopByHop = (headers) =>
  Object.fromEntries(Object.entries(headers).filter(([name]) => !hopByHop.has(name)));

const deny = (res, message) => {
  res.writeHead(401, { 'content-type': 'application/json' });
  res.end(JSON.stringify({ jsonrpc: '2.0', error: { code: -32001, message: `Unauthorized: ${message}` }, id: null }));
};

// Shows what a rejected token claimed, so a wrong TELEPORT_APP_URI is easy to spot.
const describe = (token) => {
  try {
    const { iss, aud, username } = decodeJwt(token);
    return ` (token iss=${JSON.stringify(iss)} aud=${JSON.stringify(aud)} user=${JSON.stringify(username)})`;
  } catch {
    return '';
  }
};

const verify = async (req) => {
  const token = req.headers['teleport-jwt-assertion'];
  if (typeof token !== 'string' || token === '') {
    throw new Error('missing Teleport-Jwt-Assertion header');
  }
  try {
    await jwtVerify(token, jwks, { issuer, audience, algorithms: ['ES256', 'RS256'] });
  } catch (err) {
    throw new Error(`${err.code ?? err.message}${describe(token)}`);
  }
};

const forward = (req, res) => {
  const headers = withoutHopByHop(req.headers);
  delete headers['teleport-jwt-assertion'];
  headers.host = `127.0.0.1:${upstreamPort}`;

  const upstream = http.request(
    { host: '127.0.0.1', port: upstreamPort, method: req.method, path: req.url, headers },
    (upstreamRes) => {
      res.writeHead(upstreamRes.statusCode ?? 502, withoutHopByHop(upstreamRes.headers));
      upstreamRes.pipe(res);
    },
  );
  upstream.on('error', (err) => {
    if (res.headersSent) {
      res.destroy(err);
    } else {
      res.writeHead(502, { 'content-type': 'text/plain' }).end('upstream unavailable\n');
    }
  });
  // Stops a stream to supergateway when the client goes away.
  res.on('close', () => upstream.destroy());
  req.pipe(upstream);
};

const server = http.createServer(async (req, res) => {
  const path = new URL(req.url ?? '/', 'http://localhost').pathname;
  if (!unauthenticatedPaths.has(path)) {
    try {
      await verify(req);
    } catch (err) {
      console.error(`teleport-auth: rejected ${req.method} ${path}: ${err.message}`);
      deny(res, 'a valid Teleport JWT is required');
      return;
    }
  }
  forward(req, res);
});

server.listen(listenPort, () => {
  console.error(`teleport-auth: listening on ${listenPort}, issuer ${issuer}, audience ${audience.join(', ')}`);
});

for (const signal of ['SIGTERM', 'SIGINT']) {
  process.on(signal, () => {
    server.close();
    server.closeAllConnections();
    process.exit(0);
  });
}
