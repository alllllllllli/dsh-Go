#!/usr/bin/env node
// Standalone CLI entry for dsh-go-relay/1.
import { PROTOCOL } from '../src/crypto.js';
import {
  DEFAULT_HEARTBEAT_MS,
  DEFAULT_MAX_STREAMS_PER_HOST,
  DEFAULT_MAX_TOTAL_STREAMS,
} from '../src/hub.js';
import { parseIceConfig } from '../src/ice.js';
import { createRelayServer } from '../src/server.js';

function parsePositiveInt(value, fallback, name) {
  if (value === undefined || value === '') return fallback;
  const n = Number(value);
  if (!Number.isInteger(n) || n <= 0) {
    console.error(`Invalid ${name}: ${value}`);
    process.exit(2);
  }
  return n;
}

function parsePort(value, fallback) {
  if (value === undefined || value === '') return fallback;
  const n = Number(value);
  if (!Number.isInteger(n) || n < 0 || n > 65535) {
    console.error(`Invalid PORT: ${value}`);
    process.exit(2);
  }
  return n;
}

function parseArgs(argv) {
  const opts = {};
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '-h' || arg === '--help') {
      console.log(
        'Usage: dsh-go-relay [--host 0.0.0.0] [--port 8787] [--base-path /] [--heartbeat-ms 25000]\n'
        + '       dsh-go-relay --sakura-frp [--port 8787] [--base-path /relay] (requires RELAY_TOKEN)\n'
        + 'Env: HOST, PORT, BASE_PATH, RELAY_TOKEN, HEARTBEAT_MS, MAX_STREAMS_PER_HOST, MAX_TOTAL_STREAMS,\n'
        + '     PUBLIC_URL, STUN_URLS, TURN_URLS, TURN_SECRET, TURN_TTL_SEC',
      );
      process.exit(0);
    }
    const next = () => {
      if (i + 1 >= argv.length) {
        console.error(`Missing value for ${arg}`);
        process.exit(2);
      }
      return argv[++i];
    };
    if (arg === '--host') opts.host = next();
    else if (arg === '--port') opts.port = next();
    else if (arg === '--base-path') opts.basePath = next();
    else if (arg === '--heartbeat-ms') opts.heartbeatMs = next();
    else if (arg === '--sakura-frp') opts.sakuraFrp = true;
    else {
      console.error(`Unknown argument: ${arg}`);
      process.exit(2);
    }
  }
  return opts;
}

const cli = parseArgs(process.argv.slice(2));
const relayToken = process.env.RELAY_TOKEN || null;
if (cli.sakuraFrp && (!relayToken?.trim() || (cli.host !== undefined && cli.host !== '127.0.0.1'))) {
  console.error('--sakura-frp requires RELAY_TOKEN and listens only on 127.0.0.1');
  process.exit(2);
}

let ice;
try {
  ice = parseIceConfig(process.env, { strict: true });
} catch (err) {
  console.error(err.message);
  process.exit(2);
}

const relay = createRelayServer({
  host: cli.sakuraFrp ? '127.0.0.1' : cli.host ?? process.env.HOST ?? '0.0.0.0',
  port: parsePort(cli.port ?? process.env.PORT, 8787),
  basePath: cli.basePath ?? (process.env.BASE_PATH || (cli.sakuraFrp ? '/relay' : '/')),
  publicUrl: process.env.PUBLIC_URL || null,
  relayToken,
  heartbeatMs: parsePositiveInt(cli.heartbeatMs ?? process.env.HEARTBEAT_MS, DEFAULT_HEARTBEAT_MS, 'HEARTBEAT_MS'),
  maxStreamsPerHost: parsePositiveInt(process.env.MAX_STREAMS_PER_HOST, DEFAULT_MAX_STREAMS_PER_HOST, 'MAX_STREAMS_PER_HOST'),
  maxTotalStreams: parsePositiveInt(process.env.MAX_TOTAL_STREAMS, DEFAULT_MAX_TOTAL_STREAMS, 'MAX_TOTAL_STREAMS'),
  stunUrls: ice.stunUrls,
  turnUrls: ice.turnUrls,
  turnSecret: ice.turnSecret,
  turnTtlSec: ice.turnTtlSec,
});

const iceParts = [];
if (ice.stunUrls.length > 0) iceParts.push('stun');
if (ice.turnUrls.length > 0 && ice.turnSecret) iceParts.push('turn');
const iceMode = iceParts.length > 0 ? iceParts.join('+') : 'none';

const info = await relay.start();
console.log(
  `dsh-go-relay listening on ${info.httpUrl || '/'} `
  + `(protocol=${PROTOCOL}, auth=${relayToken ? 'token' : 'open'}, ice=${iceMode})`,
);
if (cli.sakuraFrp) {
  console.log(`SakuraFrp target: ${info.host}:${info.port}. In dsh-Go, use wss://<tunnel-domain[:port]>${info.basePath}`);
}

let shuttingDown = false;
async function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;
  const force = setTimeout(() => process.exit(1), 5000);
  force.unref();
  try {
    await relay.close();
    console.log(`dsh-go-relay stopped (${signal})`);
    process.exit(0);
  } catch (err) {
    console.error('dsh-go-relay shutdown error:', err);
    process.exit(1);
  }
}

process.on('SIGINT', () => shutdown('SIGINT'));
process.on('SIGTERM', () => shutdown('SIGTERM'));
