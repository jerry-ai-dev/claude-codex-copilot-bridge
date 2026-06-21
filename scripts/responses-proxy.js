const http = require('http');
const { URL } = require('url');
const { Readable } = require('stream');

const COPILOT_API_PORT = process.env.COPILOT_API_PORT || '4141';
const PROXY_PORT = Number(process.env.PROXY_PORT || 4142);
const COPILOT_API_BASE = `http://localhost:${COPILOT_API_PORT}`;

function decodeJwtPayload(token) {
  try {
    const parts = token.split('.');
    if (parts.length < 2) return null;
    const b64 = parts[1].replace(/-/g, '+').replace(/_/g, '/');
    const padded = b64 + '='.repeat((4 - (b64.length % 4)) % 4);
    return JSON.parse(Buffer.from(padded, 'base64').toString('utf8'));
  } catch {
    return null;
  }
}

function resolveBackendFromToken(token) {
  const payload = decodeJwtPayload(token) || {};
  const kind = String(payload.kind || payload.plan_type || payload.copilot_plan || '').toLowerCase();

  if (kind.includes('enterprise')) return 'https://api.enterprise.githubcopilot.com';
  if (kind.includes('business')) return 'https://api.business.githubcopilot.com';
  return 'https://api.githubcopilot.com';
}

async function getCopilotToken() {
  const res = await fetch(`${COPILOT_API_BASE}/token`);
  if (!res.ok) {
    const body = await res.text().catch(() => '');
    throw new Error(`Unable to fetch /token (${res.status}): ${body}`);
  }
  const json = await res.json();

  const token = json.token || json.access_token || json.copilot_token;
  if (!token) throw new Error('No token field found in /token response');

  return token;
}

function collectBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

function buildCopilotHeaders(incomingHeaders, token) {
  const headers = { ...incomingHeaders };
  delete headers.host;

  headers.authorization = `Bearer ${token}`;
  headers.accept = headers.accept || 'application/json';
  headers['content-type'] = headers['content-type'] || 'application/json';

  // Copilot responses backend expects IDE identity headers for IDE auth tokens.
  headers['editor-version'] = headers['editor-version'] || 'vscode/1.125.0';
  headers['editor-plugin-version'] = headers['editor-plugin-version'] || 'copilot-chat/0.29.0';
  headers['copilot-integration-id'] = headers['copilot-integration-id'] || 'vscode-chat';
  headers['user-agent'] = headers['user-agent'] || 'GitHubCopilotChat/0.29.0';

  return headers;
}

async function proxyToCopilotApi(req, res) {
  try {
    const target = new URL(req.url, `${COPILOT_API_BASE}`);
    const body = await collectBody(req);

    const headers = { ...req.headers };
    delete headers.host;

    const upstream = await fetch(target, {
      method: req.method,
      headers,
      body: ['GET', 'HEAD'].includes(req.method || 'GET') ? undefined : body,
      redirect: 'manual',
    });

    res.writeHead(upstream.status, Object.fromEntries(upstream.headers.entries()));

    if (!upstream.body) {
      res.end();
      return;
    }

    Readable.fromWeb(upstream.body).pipe(res);
  } catch (err) {
    res.writeHead(502, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ error: String(err.message || err) }));
  }
}

async function proxyResponses(req, res) {
  try {
    const token = await getCopilotToken();
    const backend = resolveBackendFromToken(token);
    const target = new URL('/v1/responses', backend);
    const body = await collectBody(req);

    const headers = buildCopilotHeaders(req.headers, token);

    const upstream = await fetch(target, {
      method: req.method,
      headers,
      body: ['GET', 'HEAD'].includes(req.method || 'GET') ? undefined : body,
      redirect: 'manual',
    });

    res.writeHead(upstream.status, Object.fromEntries(upstream.headers.entries()));

    if (!upstream.body) {
      res.end();
      return;
    }

    Readable.fromWeb(upstream.body).pipe(res);
  } catch (err) {
    res.writeHead(502, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ error: String(err.message || err) }));
  }
}

const server = http.createServer(async (req, res) => {
  if (!req.url) {
    res.writeHead(400, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ error: 'Missing request URL' }));
    return;
  }

  if (req.url === '/healthz') {
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ ok: true, proxyPort: PROXY_PORT, copilotApiPort: COPILOT_API_PORT }));
    return;
  }

  if (req.url.startsWith('/v1/responses')) {
    await proxyResponses(req, res);
    return;
  }

  await proxyToCopilotApi(req, res);
});

server.listen(PROXY_PORT, () => {
  console.log(`[responses-proxy] listening on http://localhost:${PROXY_PORT}`);
  console.log(`[responses-proxy] passthrough -> ${COPILOT_API_BASE}`);
});
