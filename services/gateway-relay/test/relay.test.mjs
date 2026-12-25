import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { EventEmitter } from 'node:events';
import { randomBytes } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import {
  PROTOCOL,
  computeProof,
  decodeKey32,
  generateX25519KeyPair,
  keyHash,
  toBase64Url,
  x25519SharedSecret,
} from '../src/crypto.js';
import { MAX_PAIRING_OFFER_MS, RelayHub } from '../src/hub.js';
import { createRelayServer } from '../src/server.js';

/** Thin wrapper around Node 22 built-in WebSocket with ordered message & close queues. */
function openWs(url) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(url);
    ws.binaryType = 'arraybuffer';
    const messages = [];
    const waiters = [];
    let closedEvent = null;
    const closeWaiters = [];

    ws.addEventListener('message', (ev) => {
      const item = typeof ev.data === 'string'
        ? { isBinary: false, data: ev.data }
        : { isBinary: true, data: Buffer.from(ev.data) };
      if (waiters.length) waiters.shift().resolve(item);
      else messages.push(item);
    });

    ws.addEventListener('close', (ev) => {
      closedEvent = { code: ev.code, reason: ev.reason };
      while (closeWaiters.length) closeWaiters.shift()(closedEvent);
      while (waiters.length) waiters.shift().reject(new Error(`closed (${ev.code})`));
    });

    const handle = {
      ws,
      sendJson(obj) {
        ws.send(JSON.stringify(obj));
      },
      sendBin(buf) {
        ws.send(buf);
      },
      close(code = 1000, reason = '') {
        ws.close(code, reason);
      },
      nextMessage(timeoutMs = 3000) {
        if (messages.length) return Promise.resolve(messages.shift());
        if (closedEvent) return Promise.reject(new Error(`closed (${closedEvent.code})`));
        return new Promise((res, rej) => {
          const timer = setTimeout(() => rej(new Error('timeout waiting for message')), timeoutMs);
          waiters.push({
            resolve: (item) => { clearTimeout(timer); res(item); },
            reject: (err) => { clearTimeout(timer); rej(err); },
          });
        });
      },
      async nextJson(timeoutMs = 3000) {
        const msg = await this.nextMessage(timeoutMs);
        assert.equal(msg.isBinary, false, 'expected text JSON frame');
        return JSON.parse(msg.data);
      },
      async nextBin(timeoutMs = 3000) {
        const msg = await this.nextMessage(timeoutMs);
        assert.equal(msg.isBinary, true, 'expected binary frame');
        return msg.data;
      },
      waitClose(timeoutMs = 3000) {
        if (closedEvent) return Promise.resolve(closedEvent);
        return new Promise((res, rej) => {
          const timer = setTimeout(() => rej(new Error('timeout waiting for close')), timeoutMs);
          closeWaiters.push((ev) => { clearTimeout(timer); res(ev); });
        });
      },
    };

    ws.addEventListener('open', () => resolve(handle), { once: true });
    ws.addEventListener('error', () => {
      if (ws.readyState !== WebSocket.OPEN) reject(new Error(`ws connect failed: ${url}`));
    }, { once: true });
  });
}

async function registerHost(wsUrl, keyPair = generateX25519KeyPair(), { auth, queryId } = {}) {
  const id = keyHash(keyPair.publicKey);
  const pubB64 = toBase64Url(keyPair.publicKey);
  const qs = queryId === null ? '' : `?id=${queryId ?? id}`;
  const conn = await openWs(`${wsUrl}/v1/host${qs}`);
  conn.sendJson({ type: 'register', v: 1, publicKey: pubB64, ...(auth !== undefined ? { auth } : {}) });
  const challenge = await conn.nextJson();
  assert.equal(challenge.type, 'challenge');
  const serverPub = decodeKey32(challenge.serverPublicKey);
  assert.ok(serverPub);
  const shared = x25519SharedSecret(keyPair.privateKey, serverPub);
  assert.ok(shared);
  const proof = computeProof(shared, challenge.nonce, pubB64);
  conn.sendJson({ type: 'prove', proof });
  const registered = await conn.nextJson();
  assert.equal(registered.type, 'registered');
  assert.equal(registered.v, 1);
  return { conn, keyPair, id, pubB64, registered };
}

async function startRelay(t, opts = {}) {
  const relay = createRelayServer({ host: '127.0.0.1', port: 0, ...opts });
  const info = await relay.start();
  t.after(() => relay.close());
  return { relay, ...info };
}

test('healthz Link header includes BASE_PATH for GET and HEAD', async (t) => {
  const { httpUrl } = await startRelay(t, { basePath: '/relay' });
  const res = await fetch(`${httpUrl}/healthz`);
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('cache-control'), 'no-store');
  assert.equal(res.headers.get('link'), '</relay/v1/join>; rel="dsh-go-join"');
  assert.deepEqual(await res.json(), { ok: true, protocol: PROTOCOL });

  const head = await fetch(`${httpUrl}/healthz`, { method: 'HEAD' });
  assert.equal(head.status, 200);
  assert.equal(head.headers.get('link'), '</relay/v1/join>; rel="dsh-go-join"');
  assert.equal(await head.text(), '');

  const notFound = await fetch(`${httpUrl}/nope`);
  assert.equal(notFound.status, 404);
});

test('join endpoint discovers relay capabilities without exposing a token', async (t) => {
  const token = 'join-secret-never-echoed';
  const { httpUrl } = await startRelay(t, { relayToken: token, basePath: '/relay' });

  const publicRes = await fetch(`${httpUrl}/v1/join`);
  assert.equal(publicRes.status, 200);
  assert.equal(publicRes.headers.get('link'), '</relay/v1/join>; rel="dsh-go-join"');
  const publicJoin = await publicRes.json();
  assert.equal(publicJoin.v, 1);
  assert.equal(publicJoin.joinProtocol, 'dsh-go-join/1');
  assert.equal(publicJoin.protocol, PROTOCOL);
  assert.equal(publicJoin.relay.basePath, '/relay');
  assert.equal(publicJoin.relay.endpoints.dial, '/relay/v1/dial?id={keyHash}');
  assert.equal(publicJoin.auth.required, true);
  assert.equal(publicJoin.auth.verified, false);
  assert.equal(publicJoin.pairing.available, false);
  assert.equal(JSON.stringify(publicJoin).includes('pairLink'), false);
  assert.equal(JSON.stringify(publicJoin).includes(token), false);

  const verifiedRes = await fetch(`${httpUrl}/join`, {
    headers: { authorization: `Bearer ${token}` },
  });
  assert.equal(verifiedRes.status, 200);
  assert.equal((await verifiedRes.json()).auth.verified, true);

  const deniedRes = await fetch(`${httpUrl}/v1/join`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ v: 1 }),
  });
  assert.equal(deniedRes.status, 401);
  assert.deepEqual(await deniedRes.json(), {
    error: 'relay-auth-required',
    protocol: PROTOCOL,
    joinProtocol: 'dsh-go-join/1',
    auth: { scheme: 'Bearer', required: true, verified: false },
  });
});

test('PUBLIC_URL must match BASE_PATH and default direct URLs remain available', async (t) => {
  assert.throws(
    () => createRelayServer({ basePath: '/relay', publicUrl: 'https://relay.example.com/other' }),
    /PUBLIC_URL.*path matches BASE_PATH/,
  );

  const { httpUrl } = await startRelay(t, {
    basePath: '/relay',
    publicUrl: 'https://relay.example.com/relay/',
  });
  const configured = await fetch(`${httpUrl}/v1/join`);
  assert.equal((await configured.json()).relay.baseUrl, 'https://relay.example.com/relay');

  const direct = await startRelay(t);
  const defaultJoin = await fetch(`${direct.httpUrl}/v1/join`);
  assert.equal((await defaultJoin.json()).relay.baseUrl, direct.httpUrl);

  const proxiedJoin = await fetch(`${direct.httpUrl}/v1/join`, {
    headers: { 'x-forwarded-host': 'public.example.com', 'x-forwarded-proto': 'https' },
  });
  assert.equal((await proxiedJoin.json()).relay.baseUrl, null);
});

test('join endpoint never exposes pairing offers on public discovery or tokenless relays', async (t) => {
  const token = 'offer-never-on-get';
  const protectedRelay = await startRelay(t, { relayToken: token });
  const host = await registerHost(protectedRelay.wsUrl, generateX25519KeyPair(), { auth: token });
  const pairSecret = toBase64Url(randomBytes(16));
  const pairLink = `dshgo://pair?v=1&k=${host.pubB64}&s=${pairSecret}&r=${encodeURIComponent(protectedRelay.httpUrl)}`;
  host.conn.sendJson({ type: 'pairing-offer', v: 1, link: pairLink, expiresAt: Date.now() + 30_000 });

  const publicGet = await fetch(`${protectedRelay.httpUrl}/v1/join`);
  const publicBody = await publicGet.json();
  assert.equal(publicBody.pairing.available, false);
  assert.equal(JSON.stringify(publicBody).includes(pairSecret), false);

  const anonymousRelay = await startRelay(t);
  const anonymousPost = await fetch(`${anonymousRelay.httpUrl}/v1/join`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ v: 1 }),
  });
  assert.equal(anonymousPost.status, 403);
  assert.deepEqual(await anonymousPost.json(), { error: 'join-auth-not-configured' });

  const authenticatedPost = await fetch(`${protectedRelay.httpUrl}/v1/join`, {
    method: 'POST',
    headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
    body: JSON.stringify({ v: 1 }),
  });
  assert.equal(authenticatedPost.status, 200);
  const authenticatedBody = await authenticatedPost.json();
  assert.equal(authenticatedBody.pairing.pairLink, pairLink);
  assert.equal(authenticatedBody.pairing.available, true);
  assert.ok(authenticatedBody.pairing.expiresAt > Date.now());
});

test('join endpoint validates existing pair link keyHash and relay without returning its secret', async (t) => {
  const token = 'join-pair-token';
  const { httpUrl, wsUrl, relay } = await startRelay(t, { relayToken: token });
  const host = await registerHost(wsUrl, generateX25519KeyPair(), { auth: token });
  const pairSecret = toBase64Url(randomBytes(16));
  const pairLink = `dshgo://pair?v=1&k=${host.pubB64}&s=${pairSecret}&r=${encodeURIComponent(httpUrl)}`;

  const res = await fetch(`${httpUrl}/v1/join?keyHash=${host.id}`, {
    method: 'POST',
    headers: {
      authorization: `Bearer ${token}`,
      'content-type': 'application/json',
    },
    body: JSON.stringify({ v: 1, pairLink, keyHash: host.id }),
  });
  assert.equal(res.status, 200);
  const join = await res.json();
  assert.deepEqual(join.target, { keyHash: host.id, online: true });
  assert.deepEqual(join.pairing.verification, {
    valid: true,
    keyHash: host.id,
    relayMatches: true,
  });
  assert.equal(JSON.stringify(join).includes(pairSecret), false);
  assert.equal(JSON.stringify(join).includes(token), false);
  await relay.close();
});

test('join endpoint rejects pair links whose keyHash or relay does not match', async (t) => {
  const token = 'join-validation-token';
  const { httpUrl } = await startRelay(t, { relayToken: token });
  const keyPair = generateX25519KeyPair();
  const id = keyHash(keyPair.publicKey);
  const otherId = keyHash(generateX25519KeyPair().publicKey);
  const base = `dshgo://pair?v=1&k=${toBase64Url(keyPair.publicKey)}&s=${toBase64Url(randomBytes(16))}`;
  const headers = { authorization: `Bearer ${token}`, 'content-type': 'application/json' };

  const mismatchKey = await fetch(`${httpUrl}/v1/join`, {
    method: 'POST',
    headers,
    body: JSON.stringify({ pairLink: base, keyHash: otherId }),
  });
  assert.equal(mismatchKey.status, 400);
  assert.deepEqual(await mismatchKey.json(), { error: 'pair-link-keyHash-mismatch' });

  const mismatchRelay = await fetch(`${httpUrl}/v1/join`, {
    method: 'POST',
    headers,
    body: JSON.stringify({ pairLink: `${base}&r=${encodeURIComponent('https://other.example/relay')}` }),
  });
  assert.equal(mismatchRelay.status, 409);
  assert.deepEqual(await mismatchRelay.json(), { error: 'pair-link-relay-mismatch' });
});

test('pairing offers are bound to the registering host and reject expired or overlong TTLs', async (t) => {
  let now = Date.now();
  const token = 'pairing-offer-policy-token';
  const { wsUrl } = await startRelay(t, { relayToken: token, now: () => now });

  const first = await registerHost(wsUrl, generateX25519KeyPair(), { auth: token });
  const other = generateX25519KeyPair();
  const wrongHostLink = `dshgo://pair?v=1&k=${toBase64Url(other.publicKey)}&s=${toBase64Url(randomBytes(16))}`;
  first.conn.sendJson({
    type: 'pairing-offer',
    v: 1,
    link: wrongHostLink,
    expiresAt: now + 30_000,
  });
  const wrongHostError = await first.conn.nextJson();
  assert.deepEqual(wrongHostError, {
    type: 'error',
    code: 'bad-request',
    message: 'pairing offer is invalid, expired, or not bound to this host',
  });
  assert.equal((await first.conn.waitClose()).code, 4000);

  const expired = await registerHost(wsUrl, generateX25519KeyPair(), { auth: token });
  const expiredLink = `dshgo://pair?v=1&k=${expired.pubB64}&s=${toBase64Url(randomBytes(16))}`;
  expired.conn.sendJson({
    type: 'pairing-offer',
    v: 1,
    link: expiredLink,
    expiresAt: now - 1,
  });
  const expiredError = await expired.conn.nextJson();
  assert.deepEqual(expiredError, {
    type: 'error',
    code: 'bad-request',
    message: 'pairing offer is invalid, expired, or not bound to this host',
  });
  assert.equal((await expired.conn.waitClose()).code, 4000);

  const overlong = await registerHost(wsUrl, generateX25519KeyPair(), { auth: token });
  const overlongLink = `dshgo://pair?v=1&k=${overlong.pubB64}&s=${toBase64Url(randomBytes(16))}`;
  overlong.conn.sendJson({
    type: 'pairing-offer',
    v: 1,
    link: overlongLink,
    expiresAt: now + MAX_PAIRING_OFFER_MS + 1,
  });
  const overlongError = await overlong.conn.nextJson();
  assert.deepEqual(overlongError, {
    type: 'error',
    code: 'bad-request',
    message: 'pairing offer is invalid, expired, or not bound to this host',
  });
  assert.equal((await overlong.conn.waitClose()).code, 4000);
});

test('authenticated join stops returning a pairing offer after its expiry', async (t) => {
  let now = Date.now();
  const token = 'pairing-expiry-token';
  const { httpUrl, wsUrl } = await startRelay(t, { relayToken: token, now: () => now });
  const host = await registerHost(wsUrl, generateX25519KeyPair(), { auth: token });
  const pairLink = `dshgo://pair?v=1&k=${host.pubB64}&s=${toBase64Url(randomBytes(16))}`;
  const expiresAt = now + 1_000;
  host.conn.sendJson({ type: 'pairing-offer', v: 1, link: pairLink, expiresAt });

  const request = () => fetch(`${httpUrl}/v1/join`, {
    method: 'POST',
    headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
    body: JSON.stringify({ v: 1, pairLink }),
  });

  const beforeExpiry = await request();
  assert.equal(beforeExpiry.status, 200);
  const beforeBody = await beforeExpiry.json();
  assert.equal(beforeBody.pairing.available, true);
  assert.equal(beforeBody.pairing.expiresAt, expiresAt);

  now = expiresAt;
  const afterExpiry = await request();
  assert.equal(afterExpiry.status, 200);
  const afterBody = await afterExpiry.json();
  assert.equal(afterBody.pairing.available, false);
  assert.equal('pairLink' in afterBody.pairing, false);
});

test('X25519 host registration succeeds and rejects wrong private key, bad id, or low-order key', async (t) => {
  const { wsUrl, relay } = await startRelay(t);

  // Valid registration
  const host = await registerHost(wsUrl);
  assert.equal(host.registered.heartbeatMs, 25000);
  assert.equal(relay.hub.stats().hosts, 1);

  // Wrong private key -> auth-failed + 4001
  const claimed = generateX25519KeyPair();
  const wrongKey = generateX25519KeyPair();
  const pubB64 = toBase64Url(claimed.publicKey);
  const id = keyHash(claimed.publicKey);
  const bad = await openWs(`${wsUrl}/v1/host?id=${id}`);
  bad.sendJson({ type: 'register', v: 1, publicKey: pubB64 });
  const ch = await bad.nextJson();
  const sharedWrong = x25519SharedSecret(wrongKey.privateKey, decodeKey32(ch.serverPublicKey));
  bad.sendJson({ type: 'prove', proof: computeProof(sharedWrong, ch.nonce, pubB64) });
  const err = await bad.nextJson();
  assert.equal(err.type, 'error');
  assert.equal(err.code, 'auth-failed');
  assert.equal((await bad.waitClose()).code, 4001);

  // Public key does not match ?id -> unauthorized + 4001
  const mismatch = await openWs(`${wsUrl}/v1/host?id=${host.id}`);
  mismatch.sendJson({ type: 'register', v: 1, publicKey: pubB64 });
  const mismatchErr = await mismatch.nextJson();
  assert.equal(mismatchErr.code, 'unauthorized');
  assert.equal((await mismatch.waitClose()).code, 4001);

  // All-zero low-order public key -> auth-failed + 4001
  const zeroPub = Buffer.alloc(32, 0);
  const lowOrder = await openWs(`${wsUrl}/v1/host?id=${keyHash(zeroPub)}`);
  lowOrder.sendJson({ type: 'register', v: 1, publicKey: toBase64Url(zeroPub) });
  const lowErr = await lowOrder.nextJson();
  assert.equal(lowErr.code, 'auth-failed');
  assert.equal((await lowOrder.waitClose()).code, 4001);

  host.conn.close();
  await host.conn.waitClose();
});

test('host replacement closes old control WS with 4003 replaced and routes dials to new host', async (t) => {
  const { wsUrl } = await startRelay(t);
  const keyPair = generateX25519KeyPair();
  const host1 = await registerHost(wsUrl, keyPair);
  const host2 = await registerHost(wsUrl, keyPair);

  const closed1 = await host1.conn.waitClose();
  assert.equal(closed1.code, 4003);
  assert.equal(closed1.reason, 'replaced');

  // Dial goes to host2 cleanly
  const dialer = await openWs(`${wsUrl}/v1/dial?id=${host2.id}`);
  dialer.sendJson({ type: 'dial', v: 1, target: host2.id });
  const incoming = await host2.conn.nextJson();
  assert.equal(incoming.type, 'incoming');
  assert.ok(incoming.streamId && incoming.ticket);

  dialer.close();
  host2.conn.close();
});

test('heartbeat responds to client ping and closes unresponsive host after 2 missed intervals', async (t) => {
  const { wsUrl } = await startRelay(t, { heartbeatMs: 60 });

  // Active host answering pings stays alive beyond 4 intervals
  const alive = await registerHost(wsUrl);
  alive.conn.sendJson({ type: 'ping', t: 12345 });
  const clientPong = await alive.conn.nextJson();
  assert.deepEqual(clientPong, { type: 'pong', t: 12345 });

  for (let i = 0; i < 3; i++) {
    const ping = await alive.conn.nextJson();
    assert.equal(ping.type, 'ping');
    assert.equal(typeof ping.t, 'number');
    alive.conn.sendJson({ type: 'pong', t: ping.t });
  }
  alive.conn.close();

  // Silent host gets 2 pings and is closed after 2 missed intervals
  const silent = await registerHost(wsUrl);
  const p1 = await silent.conn.nextJson();
  const p2 = await silent.conn.nextJson();
  assert.equal(p1.type, 'ping');
  assert.equal(p2.type, 'ping');
  const closed = await silent.conn.waitClose();
  assert.equal(closed.code, 4008);
});

test('RELAY_TOKEN protects /v1/host and /v1/dial while /v1/attach uses one-time ticket', async (t) => {
  const token = 's3cr3t-relay-token-value';
  const { wsUrl } = await startRelay(t, { relayToken: token });
  const kp = generateX25519KeyPair();
  const id = keyHash(kp.publicKey);

  // Host without token -> 4001 unauthorized
  const badHost = await openWs(`${wsUrl}/v1/host?id=${id}`);
  badHost.sendJson({ type: 'register', v: 1, publicKey: toBase64Url(kp.publicKey) });
  assert.equal((await badHost.nextJson()).code, 'unauthorized');
  assert.equal((await badHost.waitClose()).code, 4001);

  // Host with valid token succeeds
  const host = await registerHost(wsUrl, kp, { auth: token });

  // Dialer with wrong token -> 4001 unauthorized
  const badDial = await openWs(`${wsUrl}/v1/dial?id=${id}`);
  badDial.sendJson({ type: 'dial', v: 1, target: id, auth: 'wrong-token' });
  assert.equal((await badDial.nextJson()).code, 'unauthorized');
  assert.equal((await badDial.waitClose()).code, 4001);

  // Dialer with valid token + host attach without token -> ready
  const dialer = await openWs(`${wsUrl}/v1/dial?id=${id}`);
  dialer.sendJson({ type: 'dial', v: 1, target: id, auth: token });
  const inc = await host.conn.nextJson();
  const attach = await openWs(`${wsUrl}/v1/attach?id=${id}`);
  attach.sendJson({ type: 'attach', v: 1, streamId: inc.streamId, ticket: inc.ticket });

  const [r1, r2] = await Promise.all([attach.nextJson(), dialer.nextJson()]);
  assert.deepEqual(r1, { type: 'ready', streamId: inc.streamId });
  assert.deepEqual(r2, { type: 'ready', streamId: inc.streamId });

  dialer.close();
  host.conn.close();
});

test('dial handles host-offline (4004), timeout (4008), host disconnect, and busy caps (4029)', async (t) => {
  const { wsUrl, relay } = await startRelay(t, {
    ticketTtlMs: 120,
    maxStreamsPerHost: 2,
    maxTotalStreams: 3,
  });

  // 1. Offline host -> 4004
  const offlineId = keyHash(generateX25519KeyPair().publicKey);
  const dOffline = await openWs(`${wsUrl}/v1/dial?id=${offlineId}`);
  dOffline.sendJson({ type: 'dial', v: 1, target: offlineId });
  assert.equal((await dOffline.nextJson()).code, 'host-offline');
  assert.equal((await dOffline.waitClose()).code, 4004);

  // 2. Host ignores incoming -> timeout 4008
  const hostA = await registerHost(wsUrl);
  const dTimeout = await openWs(`${wsUrl}/v1/dial?id=${hostA.id}`);
  dTimeout.sendJson({ type: 'dial', v: 1, target: hostA.id });
  await hostA.conn.nextJson(); // incoming
  assert.equal((await dTimeout.nextJson()).code, 'timeout');
  assert.equal((await dTimeout.waitClose()).code, 4008);

  // 3. Per-host cap (2) and global cap (3) -> busy 4029
  const hostB = await registerHost(wsUrl);
  const dA1 = await openWs(`${wsUrl}/v1/dial?id=${hostA.id}`);
  const dA2 = await openWs(`${wsUrl}/v1/dial?id=${hostA.id}`);
  dA1.sendJson({ type: 'dial', v: 1, target: hostA.id });
  dA2.sendJson({ type: 'dial', v: 1, target: hostA.id });
  await hostA.conn.nextJson();
  await hostA.conn.nextJson();

  const dA3 = await openWs(`${wsUrl}/v1/dial?id=${hostA.id}`);
  dA3.sendJson({ type: 'dial', v: 1, target: hostA.id });
  assert.equal((await dA3.nextJson()).code, 'busy');
  assert.equal((await dA3.waitClose()).code, 4029);

  // Host B takes the 3rd global slot; 4th global dial hits global busy cap
  const dB1 = await openWs(`${wsUrl}/v1/dial?id=${hostB.id}`);
  dB1.sendJson({ type: 'dial', v: 1, target: hostB.id });
  await hostB.conn.nextJson();

  const dB2 = await openWs(`${wsUrl}/v1/dial?id=${hostB.id}`);
  dB2.sendJson({ type: 'dial', v: 1, target: hostB.id });
  assert.equal((await dB2.nextJson()).code, 'busy');
  assert.equal((await dB2.waitClose()).code, 4029);

  // 4. Host disconnect immediately fails pending dialers with 4008 timeout
  hostA.conn.close();
  assert.equal((await dA1.nextJson()).code, 'timeout');
  assert.equal((await dA1.waitClose()).code, 4008);
  assert.equal((await dA2.nextJson()).code, 'timeout');
  assert.equal((await dA2.waitClose()).code, 4008);

  dB1.close();
  await dB1.waitClose();
  hostB.conn.close();
  await hostB.conn.waitClose();
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(relay.hub.stats().totalStreams, 0);
});

test('attach rejects invalid ticket, wrong id, and single-use replay (4001)', async (t) => {
  const { wsUrl } = await startRelay(t);
  const host = await registerHost(wsUrl);
  const otherId = keyHash(generateX25519KeyPair().publicKey);

  const dialer = await openWs(`${wsUrl}/v1/dial?id=${host.id}`);
  dialer.sendJson({ type: 'dial', v: 1, target: host.id });
  const inc = await host.conn.nextJson();

  // Wrong ticket
  const badTicket = await openWs(`${wsUrl}/v1/attach?id=${host.id}`);
  badTicket.sendJson({ type: 'attach', v: 1, streamId: inc.streamId, ticket: 'wrong' });
  assert.equal((await badTicket.nextJson()).code, 'invalid-ticket');
  assert.equal((await badTicket.waitClose()).code, 4001);

  // Wrong ?id
  const badId = await openWs(`${wsUrl}/v1/attach?id=${otherId}`);
  badId.sendJson({ type: 'attach', v: 1, streamId: inc.streamId, ticket: inc.ticket });
  assert.equal((await badId.nextJson()).code, 'invalid-ticket');
  assert.equal((await badId.waitClose()).code, 4001);

  // Missing ?id
  const noId = await openWs(`${wsUrl}/v1/attach`);
  noId.sendJson({ type: 'attach', v: 1, streamId: inc.streamId, ticket: inc.ticket });
  assert.equal((await noId.nextJson()).code, 'invalid-ticket');
  assert.equal((await noId.waitClose()).code, 4001);

  // Valid attach consumes the one-time ticket
  const attach = await openWs(`${wsUrl}/v1/attach?id=${host.id}`);
  attach.sendJson({ type: 'attach', v: 1, streamId: inc.streamId, ticket: inc.ticket });
  assert.equal((await attach.nextJson()).type, 'ready');
  assert.equal((await dialer.nextJson()).type, 'ready');

  // Replaying the exact same ticket must fail with invalid-ticket + 4001
  const replay = await openWs(`${wsUrl}/v1/attach?id=${host.id}`);
  replay.sendJson({ type: 'attach', v: 1, streamId: inc.streamId, ticket: inc.ticket });
  assert.equal((await replay.nextJson()).code, 'invalid-ticket');
  assert.equal((await replay.waitClose()).code, 4001);

  attach.close();
  await dialer.waitClose();
  host.conn.close();
});

test('bidirectional binary streaming, exact 128 KiB frame, >128 KiB rejection, and close propagation', async (t) => {
  const { wsUrl, relay } = await startRelay(t);
  const host = await registerHost(wsUrl);

  async function openTunnel() {
    const dialer = await openWs(`${wsUrl}/v1/dial?id=${host.id}`);
    dialer.sendJson({ type: 'dial', v: 1, target: host.id });
    const inc = await host.conn.nextJson();
    const attach = await openWs(`${wsUrl}/v1/attach?id=${host.id}`);
    attach.sendJson({ type: 'attach', v: 1, streamId: inc.streamId, ticket: inc.ticket });
    await Promise.all([attach.nextJson(), dialer.nextJson()]);
    return { dialer, attach };
  }

  // 1. Bidirectional streaming including exact 128 KiB (131072 B) frames & empty frame
  const t1 = await openTunnel();
  const small = randomBytes(64);
  const exactMax = randomBytes(131_072);
  const replyMax = randomBytes(131_072);

  t1.dialer.sendBin(small);
  t1.dialer.sendBin(exactMax);
  t1.dialer.sendBin(Buffer.alloc(0));
  assert.deepEqual(await t1.attach.nextBin(), small);
  assert.deepEqual(await t1.attach.nextBin(), exactMax);
  assert.equal((await t1.attach.nextBin()).length, 0);

  t1.attach.sendBin(replyMax);
  assert.deepEqual(await t1.dialer.nextBin(), replyMax);

  // Dialer closes -> host receives 1000
  t1.dialer.close(1000, 'bye');
  assert.equal((await t1.attach.waitClose()).code, 1000);

  // 2. Host closes -> dialer receives 1000
  const t2 = await openTunnel();
  t2.attach.close(1000, 'done');
  assert.equal((await t2.dialer.waitClose()).code, 1000);

  // 3. Oversized binary frame (128 KiB + 1 byte) -> sender 1009, partner 1000
  const t3 = await openTunnel();
  t3.dialer.sendBin(Buffer.alloc(131_073, 0xab));
  assert.equal((await t3.dialer.waitClose()).code, 1009);
  assert.equal((await t3.attach.waitClose()).code, 1000);

  // 4. Unexpected text frame after ready -> sender 1003, partner 1000
  const t4 = await openTunnel();
  t4.dialer.sendJson({ type: 'unexpected' });
  assert.equal((await t4.dialer.waitClose()).code, 1003);
  assert.equal((await t4.attach.waitClose()).code, 1000);

  await new Promise((r) => setTimeout(r, 30));
  assert.equal(relay.hub.stats().active, 0);
  assert.equal(relay.hub.stats().totalStreams, 0);
  host.conn.close();
});

test('backpressure cap closes slow peer with 4009 and partner with 1000', () => {
  class MockWs extends EventEmitter {
    closed = false;
    writableLength = 0;
    sentText = [];
    sentBinary = [];
    closeCode = null;
    sendText(s) { this.sentText.push(JSON.parse(s)); return true; }
    sendBinary(b) { this.sentBinary.push(b); this.writableLength += b.length; return true; }
    close(code) {
      if (this.closed) return;
      this.closed = true;
      this.closeCode = code;
      this.emit('close', code);
    }
  }

  const hub = new RelayHub({ maxBackpressureBytes: 100 });
  const kp = generateX25519KeyPair();
  const id = keyHash(kp.publicKey);
  const pubB64 = toBase64Url(kp.publicKey);

  const hostCtrl = new MockWs();
  hub.handleHost(hostCtrl, id);
  hostCtrl.emit('message', JSON.stringify({ type: 'register', v: 1, publicKey: pubB64 }), false);
  const ch = hostCtrl.sentText.pop();
  const shared = x25519SharedSecret(kp.privateKey, decodeKey32(ch.serverPublicKey));
  hostCtrl.emit('message', JSON.stringify({ type: 'prove', proof: computeProof(shared, ch.nonce, pubB64) }), false);

  const dialer = new MockWs();
  hub.handleDial(dialer, id);
  dialer.emit('message', JSON.stringify({ type: 'dial', v: 1, target: id }), false);
  const inc = hostCtrl.sentText.pop();

  const hostData = new MockWs();
  hub.handleAttach(hostData, id);
  hostData.emit('message', JSON.stringify({ type: 'attach', v: 1, streamId: inc.streamId, ticket: inc.ticket }), false);

  // Under cap (60 <= 100) forwards normally
  dialer.emit('message', Buffer.alloc(60, 1), true);
  assert.equal(hostData.closed, false);
  assert.equal(dialer.closed, false);

  // Exceeding cap (60 + 60 = 120 > 100) closes slow peer with 4009 and partner with 1000
  dialer.emit('message', Buffer.alloc(60, 2), true);
  assert.equal(hostData.closeCode, 4009);
  assert.equal(dialer.closeCode, 1000);
  assert.equal(hub.stats().active, 0);
  assert.equal(hub.stats().totalStreams, 0);

  hub.close();
});

test('subpath BASE_PATH isolates healthz and WS endpoints cleanly', async (t) => {
  const { httpUrl, wsUrl } = await startRelay(t, { basePath: '/relay/edge/' });
  const rootHttp = httpUrl.replace(/\/relay\/edge$/, '');
  const rootWs = wsUrl.replace(/\/relay\/edge$/, '');

  // Mounted subpath works
  const ok = await fetch(`${httpUrl}/healthz`);
  assert.equal(ok.status, 200);
  assert.deepEqual(await ok.json(), { ok: true, protocol: PROTOCOL });

  // Root and sibling prefix must 404 (no prefix collision on /relay/edge2)
  assert.equal((await fetch(`${rootHttp}/healthz`)).status, 404);
  assert.equal((await fetch(`${rootHttp}/relay/edge2/healthz`)).status, 404);
  await assert.rejects(() => openWs(`${rootWs}/v1/host`));

  // Full register -> dial -> attach -> binary pass-through over subpath
  const host = await registerHost(wsUrl);
  const dialer = await openWs(`${wsUrl}/v1/dial?id=${host.id}`);
  dialer.sendJson({ type: 'dial', v: 1, target: host.id });
  const inc = await host.conn.nextJson();
  const attach = await openWs(`${wsUrl}/v1/attach?id=${host.id}`);
  attach.sendJson({ type: 'attach', v: 1, streamId: inc.streamId, ticket: inc.ticket });
  await Promise.all([attach.nextJson(), dialer.nextJson()]);

  const payload = Buffer.from('opaque-noise-ciphertext');
  dialer.sendBin(payload);
  assert.deepEqual(await attach.nextBin(), payload);

  dialer.close();
  await attach.waitClose();
  host.conn.close();
});

test('optional ?id on /v1/host and /v1/dial works and graceful close sends 1001', async () => {
  const relay = createRelayServer({ host: '127.0.0.1', port: 0 });
  const { wsUrl } = await relay.start();

  // Register without ?id and dial without ?id
  const host = await registerHost(wsUrl, generateX25519KeyPair(), { queryId: null });
  const dialer = await openWs(`${wsUrl}/v1/dial`);
  dialer.sendJson({ type: 'dial', v: 1, target: host.id });
  const inc = await host.conn.nextJson();
  const attach = await openWs(`${wsUrl}/v1/attach?id=${host.id}`);
  attach.sendJson({ type: 'attach', v: 1, streamId: inc.streamId, ticket: inc.ticket });
  await Promise.all([attach.nextJson(), dialer.nextJson()]);

  // Server graceful close sends 1001 going away to all active sockets
  const closePromises = [host.conn.waitClose(), dialer.waitClose(), attach.waitClose()];
  await relay.close();
  const closes = await Promise.all(closePromises);
  for (const ev of closes) assert.equal(ev.code, 1001);
});

test('CLI binary starts with env config, serves healthz, and never logs RELAY_TOKEN', async (t) => {
  const binPath = fileURLToPath(new URL('../bin/dsh-go-relay.js', import.meta.url));
  const secret = 'super-secret-never-log-me';
  const child = spawn(process.execPath, [binPath], {
    env: {
      ...process.env,
      HOST: '127.0.0.1',
      PORT: '0',
      BASE_PATH: '/cli-smoke',
      RELAY_TOKEN: secret,
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  t.after(() => {
    if (child.exitCode === null) child.kill();
  });

  const line = await new Promise((resolve, reject) => {
    let out = '';
    const timer = setTimeout(() => reject(new Error(`CLI startup timeout: ${out}`)), 5000);
    child.stdout.on('data', (chunk) => {
      out += chunk.toString('utf8');
      if (out.includes('\n')) {
        clearTimeout(timer);
        resolve(out.trim());
      }
    });
    child.once('exit', (code) => {
      clearTimeout(timer);
      reject(new Error(`CLI exited early (${code}): ${out}`));
    });
  });

  assert.equal(line.includes(secret), false, 'RELAY_TOKEN must never appear in logs');
  assert.match(line, /auth=token/);
  const match = line.match(/http:\/\/127\.0\.0\.1:(\d+)\/cli-smoke/);
  assert.ok(match, `unexpected startup line: ${line}`);

  const res = await fetch(`http://127.0.0.1:${match[1]}/cli-smoke/healthz`);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { ok: true, protocol: PROTOCOL });
});

test('SakuraFrp preset requires a token and rejects a non-loopback override', () => {
  const binPath = fileURLToPath(new URL('../bin/dsh-go-relay.js', import.meta.url));
  for (const { args, relayToken } of [
    { args: [], relayToken: '  ' },
    { args: ['--host', '0.0.0.0'], relayToken: 'test-token' },
  ]) {
    const result = spawnSync(process.execPath, [binPath, '--sakura-frp', ...args], {
      env: { ...process.env, RELAY_TOKEN: relayToken },
      encoding: 'utf8',
      timeout: 5000,
    });
    assert.equal(result.status, 2, result.error?.message ?? result.stderr);
    assert.match(result.stderr, /requires RELAY_TOKEN and listens only on 127\.0\.0\.1/);
  }
});

test('SakuraFrp preset serves the relay subpath and authenticates WebSocket dialing', async (t) => {
  const binPath = fileURLToPath(new URL('../bin/dsh-go-relay.js', import.meta.url));
  const token = 'test-sakura-relay-token';
  const child = spawn(process.execPath, [binPath, '--sakura-frp', '--port', '0'], {
    env: { ...process.env, HOST: '0.0.0.0', BASE_PATH: '', RELAY_TOKEN: token },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  t.after(() => {
    if (child.exitCode === null) child.kill();
  });
  const url = await new Promise((resolve, reject) => {
    let output = '';
    const timer = setTimeout(() => reject(new Error('SakuraFrp preset did not start')), 5000);
    child.once('error', (error) => {
      clearTimeout(timer);
      reject(error);
    });
    child.once('exit', (code) => {
      clearTimeout(timer);
      reject(new Error(`SakuraFrp preset exited with code ${code}`));
    });
    child.stdout.on('data', (chunk) => {
      output += chunk;
      if (!output.includes('SakuraFrp target:')) return;
      clearTimeout(timer);
      const match = output.match(/http:\/\/127\.0\.0\.1:\d+\/relay(?=\s)/);
      if (!match || output.includes(token)) {
        reject(new Error('Unexpected SakuraFrp startup output'));
        return;
      }
      resolve(match[0]);
    });
  });
  assert.deepEqual(await (await fetch(`${url}/healthz`)).json(), { ok: true, protocol: PROTOCOL });

  const target = keyHash(generateX25519KeyPair().publicKey);
  const wsUrl = url.replace('http://', 'ws://');
  for (const [auth, code] of [[undefined, 'unauthorized'], [token, 'host-offline']]) {
    const dialer = await openWs(`${wsUrl}/v1/dial?id=${target}`);
    dialer.sendJson({ type: 'dial', v: 1, target, auth });
    assert.equal((await dialer.nextJson()).code, code);
    await dialer.waitClose();
  }
});
