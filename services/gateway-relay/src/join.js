// Minimal HTTP join/discovery protocol for dsh-go-relay/1.
// This endpoint describes how a client can use the existing relay WebSockets.
// It never returns the relay token or the pair-link secret.
import { keyHash, PROTOCOL } from './crypto.js';

export const JOIN_PROTOCOL = 'dsh-go-join/1';
export const JOIN_PATH = '/v1/join';
export const JOIN_ALIAS_PATH = '/join';
const BASE64URL_RE = /^[A-Za-z0-9_-]+$/;

function canonicalBase64Url(value) {
  return typeof value === 'string'
    && value.length > 0
    && BASE64URL_RE.test(value)
    && Buffer.from(value, 'base64url').toString('base64url') === value;
}

function normalizeRelayUrl(value) {
  if (typeof value !== 'string' || value.length === 0) return null;
  let url;
  try {
    url = new URL(value);
  } catch {
    return null;
  }
  if (!['http:', 'https:', 'ws:', 'wss:'].includes(url.protocol)
    || url.username || url.password || url.search || url.hash || !url.hostname) {
    return null;
  }
  const scheme = url.protocol === 'http:' || url.protocol === 'ws:' ? 'http' : 'https';
  const defaultPort = scheme === 'https' ? '443' : '80';
  const port = url.port && url.port !== defaultPort ? `:${url.port}` : '';
  let path = url.pathname.replace(/\/+$/g, '');
  if (path === '/') path = '';
  return `${scheme}://${url.hostname.toLowerCase()}${port}${path}`;
}

export function relayComparable(value) {
  const normalized = normalizeRelayUrl(value);
  if (!normalized) return null;
  const url = new URL(normalized);
  return `${url.hostname.toLowerCase()}${url.port ? `:${url.port}` : ''}${url.pathname}`;
}

/** Parses the existing dshgo://pair link without exposing its secret. */
export function parsePairLink(value) {
  if (typeof value !== 'string' || value.trim().length === 0) return null;
  let url;
  try {
    url = new URL(value.trim());
  } catch {
    return null;
  }
  if (url.protocol !== 'dshgo:' || url.hostname.toLowerCase() !== 'pair') return null;
  if (url.searchParams.get('v') !== '1') return null;

  const publicKey = url.searchParams.get('k');
  const secret = url.searchParams.get('s');
  if (!canonicalBase64Url(publicKey) || Buffer.from(publicKey, 'base64url').length !== 32
    || !canonicalBase64Url(secret)) {
    return null;
  }

  const relayRaw = url.searchParams.get('r');
  const relay = relayRaw === null ? null : normalizeRelayUrl(relayRaw);
  if (relayRaw !== null && relay === null) return null;

  return {
    keyHash: keyHash(Buffer.from(publicKey, 'base64url')),
    relay,
  };
}

export function isJoinRoute(route) {
  return route === JOIN_PATH || route === JOIN_ALIAS_PATH;
}

export function requestRelayBase(req, basePath, configuredBaseUrl = null) {
  if (configuredBaseUrl !== null && configuredBaseUrl !== undefined && String(configuredBaseUrl).trim()) {
    return normalizeRelayUrl(configuredBaseUrl);
  }
  // A forwarded request indicates a proxy may expose a different public URL.
  // Without PUBLIC_URL, omit the external base instead of advertising the
  // server's private socket address.
  if (req.headers.forwarded || Object.keys(req.headers).some((name) => name.startsWith('x-forwarded-'))) return null;
  const scheme = req.socket.encrypted ? 'https' : 'http';
  const host = String(req.socket.localAddress ?? '').trim();
  const port = Number(req.socket.localPort);
  if (!host || !Number.isInteger(port) || port <= 0) return null;
  const authority = host.includes(':') ? `[${host}]` : host;
  return normalizeRelayUrl(`${scheme}://${authority}:${port}${basePath}`);
}

function websocketUrl(relayBase) {
  if (!relayBase) return null;
  return relayBase.replace(/^https:/, 'wss:').replace(/^http:/, 'ws:');
}

/** Builds a self-describing join response from the existing relay contract. */
export function buildJoinDescriptor({
  basePath,
  relayBase,
  relayTokenRequired,
  tokenVerified,
  targetKeyHash,
  targetOnline,
  pairVerification,
  pairingOffer,
}) {
  const prefix = basePath || '';
  const descriptor = {
    v: 1,
    protocol: PROTOCOL,
    joinProtocol: JOIN_PROTOCOL,
    relay: {
      baseUrl: relayBase,
      websocketUrl: websocketUrl(relayBase),
      basePath: prefix || '/',
      endpoints: {
        healthz: `${prefix}/healthz` || '/healthz',
        join: `${prefix}${JOIN_PATH}` || JOIN_PATH,
        host: `${prefix}/v1/host?id={keyHash}` || '/v1/host?id={keyHash}',
        dial: `${prefix}/v1/dial?id={keyHash}` || '/v1/dial?id={keyHash}',
        attach: `${prefix}/v1/attach?id={keyHash}` || '/v1/attach?id={keyHash}',
      },
    },
    auth: {
      scheme: 'Bearer',
      required: relayTokenRequired,
      verified: !relayTokenRequired || tokenVerified === true,
      websocketField: 'auth',
      websocketScopes: ['register', 'dial'],
    },
    identity: {
      keyHash: {
        algorithm: 'base64url-nopad(sha256(raw-x25519-public-key-32))',
        queryParameter: 'id',
      },
    },
    pairing: {
      linkScheme: 'dshgo://pair',
      version: 1,
      fields: { publicKey: 'k', secret: 's', relay: 'r' },
      secretForwarded: Boolean(pairingOffer?.link),
      secretUsedBy: 'gateway-noise',
    },
  };

  if (targetKeyHash) descriptor.target = { keyHash: targetKeyHash, online: targetOnline === true };
  if (pairVerification) descriptor.pairing.verification = pairVerification;
  if (pairingOffer?.link) {
    descriptor.pairing.available = true;
    descriptor.pairing.pairLink = pairingOffer.link;
    descriptor.pairing.expiresAt = pairingOffer.expiresAt;
  } else {
    descriptor.pairing.available = false;
  }
  return descriptor;
}
