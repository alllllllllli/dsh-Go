// HTTP + WebSocket server wiring for dsh-go-relay/1 with optional BASE_PATH subpath support.
import http from 'node:http';
import { constantTimeEqual, isKeyHash, PROTOCOL } from './crypto.js';
import { DEFAULT_MAX_FRAME_BYTES, RelayHub } from './hub.js';
import {
  buildJoinDescriptor, isJoinRoute, parsePairLink, relayComparable, requestRelayBase,
} from './join.js';
import { acceptUpgrade } from './ws.js';

const HEALTHZ_BODY = JSON.stringify({ ok: true, protocol: PROTOCOL });
const NOT_FOUND_BODY = JSON.stringify({ error: 'not-found' });
function joinLinkHeader(basePath) {
  return `<${basePath}/v1/join>; rel="dsh-go-join"`;
}

function normalizePublicUrl(value, basePath) {
  if (value === null || value === undefined || !String(value).trim()) return null;
  let url;
  try {
    url = new URL(String(value).trim());
  } catch {
    throw new Error('PUBLIC_URL must be a valid HTTP(S) URL whose path matches BASE_PATH');
  }
  const path = url.pathname.replace(/\/+$/g, '') || '';
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password
    || url.search || url.hash || path !== basePath) {
    throw new Error('PUBLIC_URL must be a valid HTTP(S) URL whose path matches BASE_PATH');
  }
  return `${url.origin}${path}`;
}

function sendJson(res, status, body, method = 'GET', headers = {}) {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'cache-control': 'no-store',
    'content-length': Buffer.byteLength(payload),
    ...headers,
  });
  res.end(method === 'HEAD' ? undefined : payload);
}

function bearerToken(req) {
  const value = req.headers.authorization;
  if (typeof value !== 'string') return null;
  const match = /^Bearer\s+([^\s]+)$/i.exec(value.trim());
  return match ? match[1] : null;
}

function readBody(req, maxBytes = 16 * 1024) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > maxBytes) {
        reject(Object.assign(new Error('request body too large'), { status: 413 }));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.once('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.once('error', reject);
  });
}

function parseJoinBody(raw) {
  if (!raw.trim()) return {};
  let body;
  try {
    body = JSON.parse(raw);
  } catch {
    return null;
  }
  return body && typeof body === 'object' && !Array.isArray(body) ? body : null;
}

export function normalizeBasePath(input) {
  const raw = String(input ?? '').trim();
  if (!raw || raw === '/') return '';
  const stripped = raw.replace(/^\/+|\/+$/g, '');
  return stripped ? `/${stripped}` : '';
}

export function stripBasePath(pathname, basePath) {
  if (!basePath) return pathname;
  if (pathname === basePath) return '/';
  if (pathname.startsWith(`${basePath}/`)) return pathname.slice(basePath.length);
  return null;
}

function parseUrl(req) {
  try {
    return new URL(req.url ?? '/', 'http://localhost');
  } catch {
    return null;
  }
}

export function createRelayServer(options = {}) {
  const host = options.host ?? '0.0.0.0';
  const port = options.port ?? 8787;
  const basePath = normalizeBasePath(options.basePath);
  const publicUrl = normalizePublicUrl(options.publicUrl, basePath);
  const maxFrameBytes = options.maxFrameBytes ?? DEFAULT_MAX_FRAME_BYTES;

  const hub = new RelayHub({
    relayToken: options.relayToken,
    heartbeatMs: options.heartbeatMs,
    ticketTtlMs: options.ticketTtlMs,
    handshakeTimeoutMs: options.handshakeTimeoutMs,
    maxStreamsPerHost: options.maxStreamsPerHost,
    maxTotalStreams: options.maxTotalStreams,
    maxFrameBytes,
    maxBackpressureBytes: options.maxBackpressureBytes,
    stunUrls: options.stunUrls,
    turnUrls: options.turnUrls,
    turnSecret: options.turnSecret,
    turnTtlSec: options.turnTtlSec,
    now: options.now,
  });

  const server = http.createServer((req, res) => {
    const url = parseUrl(req);
    const route = url ? stripBasePath(url.pathname, basePath) : null;
    if (route === '/healthz' && (req.method === 'GET' || req.method === 'HEAD')) {
      res.writeHead(200, {
        'content-type': 'application/json; charset=utf-8',
        'cache-control': 'no-store',
        'content-length': Buffer.byteLength(HEALTHZ_BODY),
        link: joinLinkHeader(basePath),
      });
      res.end(req.method === 'HEAD' ? undefined : HEALTHZ_BODY);
      return;
    }
    if (isJoinRoute(route)) {
      void handleJoinRequest(req, res, url, route, basePath, hub, options.relayToken, publicUrl).catch((error) => {
        if (res.headersSent || res.destroyed) return;
        sendJson(res, error.status === 413 ? 413 : 500, {
          error: error.status === 413 ? 'payload-too-large' : 'internal-error',
        }, req.method);
      });
      return;
    }
    res.writeHead(404, {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      'content-length': Buffer.byteLength(NOT_FOUND_BODY),
    });
    res.end(req.method === 'HEAD' ? undefined : NOT_FOUND_BODY);
  });

  async function handleJoinRequest(req, res, url, route, mountedBasePath, relayHub, relayToken, publicUrl) {
    if (req.method !== 'GET' && req.method !== 'HEAD' && req.method !== 'POST') {
      sendJson(res, 405, { error: 'method-not-allowed' }, req.method, { allow: 'GET, HEAD, POST' });
      return;
    }

    let requestedKeyHash = url.searchParams.get('keyHash') || url.searchParams.get('id') || null;
    if (requestedKeyHash !== null && !isKeyHash(requestedKeyHash)) {
      sendJson(res, 400, { error: 'invalid-keyHash' }, req.method, { link: joinLinkHeader(mountedBasePath) });
      return;
    }

    const required = typeof relayToken === 'string' && relayToken.length > 0;
    const suppliedToken = bearerToken(req);
    const verified = !required || (suppliedToken !== null && constantTimeEqual(suppliedToken, relayToken));

    let pairVerification;
    if (req.method === 'POST') {
      // Pairing offers contain a short-lived Noise pairing secret. Never hand
      // one out on an anonymous relay, even if its data channel has no token.
      if (!required) {
        sendJson(res, 403, { error: 'join-auth-not-configured' }, req.method, { link: joinLinkHeader(mountedBasePath) });
        return;
      }
      if (required && !verified) {
        sendJson(res, 401, {
          error: 'relay-auth-required',
          protocol: PROTOCOL,
          joinProtocol: 'dsh-go-join/1',
          auth: { scheme: 'Bearer', required: true, verified: false },
        }, req.method, { 'www-authenticate': 'Bearer', link: joinLinkHeader(mountedBasePath) });
        return;
      }
      const body = parseJoinBody(await readBody(req));
      if (body === null || (body.v !== undefined && body.v !== 1)) {
        sendJson(res, 400, { error: 'invalid-join-request' }, req.method, { link: joinLinkHeader(mountedBasePath) });
        return;
      }
      const link = body.pairLink ?? body.pair_link;
      if (link !== undefined && typeof link !== 'string') {
        sendJson(res, 400, { error: 'invalid-pair-link' }, req.method, { link: joinLinkHeader(mountedBasePath) });
        return;
      }
      const parsed = link === undefined ? null : parsePairLink(link);
      if (link !== undefined && parsed === null) {
        sendJson(res, 400, { error: 'invalid-pair-link' }, req.method, { link: joinLinkHeader(mountedBasePath) });
        return;
      }
      const bodyKeyHash = body.keyHash ?? body.key_hash ?? null;
      if (bodyKeyHash !== null && !isKeyHash(bodyKeyHash)) {
        sendJson(res, 400, { error: 'invalid-keyHash' }, req.method, { link: joinLinkHeader(mountedBasePath) });
        return;
      }
      const effectiveKeyHash = parsed?.keyHash ?? bodyKeyHash ?? requestedKeyHash;
      if (parsed && bodyKeyHash && parsed.keyHash !== bodyKeyHash) {
        sendJson(res, 400, { error: 'pair-link-keyHash-mismatch' }, req.method, { link: joinLinkHeader(mountedBasePath) });
        return;
      }
      if (effectiveKeyHash && requestedKeyHash && effectiveKeyHash !== requestedKeyHash) {
        sendJson(res, 400, { error: 'keyHash-mismatch' }, req.method, { link: joinLinkHeader(mountedBasePath) });
        return;
      }
      const relayBase = requestRelayBase(req, mountedBasePath, publicUrl);
      const relayMatches = parsed?.relay === null || parsed?.relay === undefined
        ? null
        : relayComparable(parsed.relay) === relayComparable(relayBase);
      if (parsed && relayMatches === false) {
        sendJson(res, 409, { error: 'pair-link-relay-mismatch' }, req.method, { link: joinLinkHeader(mountedBasePath) });
        return;
      }
      pairVerification = parsed
        ? { valid: true, keyHash: parsed.keyHash, relayMatches: relayMatches ?? true }
        : undefined;
      const targetKeyHash = effectiveKeyHash ?? (relayHub.onlineHostIds().length === 1 ? relayHub.onlineHostIds()[0] : null);
      const descriptor = buildJoinDescriptor({
        basePath: mountedBasePath,
        relayBase,
        relayTokenRequired: required,
        tokenVerified: verified,
        targetKeyHash,
        targetOnline: targetKeyHash ? relayHub.isHostOnline(targetKeyHash) : undefined,
        pairingOffer: targetKeyHash ? relayHub.pairingOffer(targetKeyHash) : null,
        pairVerification,
      });
      sendJson(res, 200, descriptor, req.method, { link: joinLinkHeader(mountedBasePath) });
      return;
    }

    const relayBase = requestRelayBase(req, mountedBasePath, publicUrl);
    requestedKeyHash ??= relayHub.onlineHostIds().length === 1 ? relayHub.onlineHostIds()[0] : null;
    const descriptor = buildJoinDescriptor({
      basePath: mountedBasePath,
      relayBase,
      relayTokenRequired: required,
      tokenVerified: verified,
      targetKeyHash: requestedKeyHash,
      targetOnline: requestedKeyHash ? relayHub.isHostOnline(requestedKeyHash) : undefined,
      // GET and HEAD are public capability probes. The temporary pairing secret
      // is returned only by the authenticated POST path above.
      pairingOffer: null,
    });
    sendJson(res, 200, descriptor, req.method, { link: joinLinkHeader(mountedBasePath) });
  }

  server.on('upgrade', (req, socket, head) => {
    const url = parseUrl(req);
    const route = url ? stripBasePath(url.pathname, basePath) : null;
    if (route !== '/v1/host' && route !== '/v1/dial' && route !== '/v1/attach') {
      socket.on('error', () => {});
      socket.end('HTTP/1.1 404 Not Found\r\nConnection: close\r\nContent-Length: 0\r\n\r\n');
      return;
    }
    const ws = acceptUpgrade(req, socket, head, { maxPayload: maxFrameBytes });
    if (!ws) return;
    const queryId = url.searchParams.get('id') || undefined;
    if (route === '/v1/host') hub.handleHost(ws, queryId);
    else if (route === '/v1/dial') hub.handleDial(ws, queryId);
    else hub.handleAttach(ws, queryId);
  });

  let closed = false;

  return {
    server,
    hub,
    basePath,
    get address() {
      return server.address();
    },
    start() {
      return new Promise((resolve, reject) => {
        const onError = (err) => reject(err);
        server.once('error', onError);
        server.listen({ host, port }, () => {
          server.off('error', onError);
          const addr = server.address();
          const listenHost = typeof addr === 'object' && addr ? addr.address : host;
          const listenPort = typeof addr === 'object' && addr ? addr.port : port;
          const displayHost = listenHost.includes(':') ? `[${listenHost}]` : listenHost;
          resolve({
            host: listenHost,
            port: listenPort,
            basePath,
            httpUrl: `http://${displayHost}:${listenPort}${basePath}`,
            wsUrl: `ws://${displayHost}:${listenPort}${basePath}`,
          });
        });
      });
    },
    close() {
      if (closed) return Promise.resolve();
      closed = true;
      hub.close();
      return new Promise((resolve) => {
        if (!server.listening) return resolve();
        server.close(() => resolve());
        server.closeAllConnections?.();
      });
    },
  };
}
