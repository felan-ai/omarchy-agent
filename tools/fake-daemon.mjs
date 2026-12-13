#!/usr/bin/env node
// A stand-in Felan daemon for working on the panel without one: the same
// newline-delimited JSON over a Unix socket, answering the requests the panel
// makes with fixed data.
//
//   node tools/fake-daemon.mjs [--socket <path>] [--scenario running|waiting|limit|codex|old]
//
// Prints FELAN_BAR_SOCKET=<path> once it listens. `old` leaves out
// host.subscriptions, as daemons before it did.

import net from 'node:net';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const argument = name => {
  const index = process.argv.indexOf(name);
  return index > 0 ? process.argv[index + 1] : undefined;
};
const scenario = argument('--scenario') ?? 'running';
const directory = argument('--socket') ? undefined : mkdtempSync(join(tmpdir(), 'felan-bar-'));
const socketPath = argument('--socket') ?? join(directory, 'ipc.sock');
const now = Date.now();
const minutes = n => n * 60_000;

const identity = { namespaceId: 'production', instanceId: '0190d4a2-0000-7000-8000-000000000001', agentDir: '/home/me/.felan', rootSet: ['/home/me/.felan'] };
const session = (id, title, extra = {}) => ({
  session: id, root: id, cwd: '/home/me/Work/felan', revision: 1, state: 'open', residency: 'warm', title,
  model: { provider: 'claude-code', id: 'claude-opus-5-5' }, lastActivity: now - minutes(8), run: { state: 'idle' },
  policy: { effective: 'host-default', generation: 0 }, ...extra,
});

const sessions = [
  session('s1', 'Plan Felan daemon stats in the menu bar', { run: { state: scenario === 'waiting' ? 'waiting' : 'running', id: 'r1' }, lastActivity: now - minutes(1) }),
  session('s1a', 'Map the daemon protocol', { root: 's1', parent: 's1', run: { state: 'running', id: 'r2' } }),
  session('s2', 'Install the design system as a skill', { cwd: '/home/me/Work', lastActivity: now - minutes(8) }),
  session('s3', 'Touchpad three-finger drag and natural scrolling', { cwd: '/home/me', lastActivity: now - minutes(11) }),
  session('s4', '<b>Markup</b> in a title stays text', { lastActivity: now - minutes(16 * 60) }),
];

const claude = scenario === 'limit'
  ? [{ label: '5h', usedPercent: 93, resetAt: new Date(now + minutes(41)).toISOString() }, { label: 'Week', usedPercent: 46, resetAt: new Date(now + minutes(4 * 1440 + 540)).toISOString() }]
  : [{ label: '5h', usedPercent: 12, resetAt: new Date(now + minutes(156)).toISOString() }, { label: 'Week', usedPercent: 10, resetAt: new Date(now + minutes(4 * 1440 + 540)).toISOString() }];
const codexLimits = [{ label: '5h', usedPercent: 3, resetAt: new Date(now + minutes(200)).toISOString() }, { label: 'Week', usedPercent: 18, resetAt: new Date(now + minutes(6 * 1440)).toISOString() }];

let codexSignedIn = scenario === 'codex';
const subscriptions = () => [
  { provider: 'anthropic', modelProvider: 'claude-code', label: 'Claude Plan', windows: claude, updatedAt: now - minutes(2) },
  ...(codexSignedIn ? [{ provider: 'codex', modelProvider: 'openai-codex', label: 'Codex Plan', windows: codexLimits, updatedAt: now - minutes(1) }] : []),
];
const catalog = () => ({
  providers: [
    { id: 'anthropic', label: 'Anthropic', configured: false, subscription: true, apiKeyLogin: true, methods: ['oauth', 'api_key'] },
    { id: 'openai-codex', label: 'OpenAI Codex', configured: codexSignedIn, subscription: true, apiKeyLogin: false, methods: ['oauth'] },
    { id: 'xai', label: 'xAI', configured: false, subscription: true, apiKeyLogin: true, methods: ['oauth', 'api_key'], oauthLabel: 'Sign in with SuperGrok or X Premium' },
  ],
  credentials: codexSignedIn ? [{ id: 'openai-codex', label: 'OpenAI Codex', type: 'oauth', subscription: true }] : [],
  dependencies: [],
});

const operations = ['hello', 'host.status', 'sessions.list', 'host.setup.catalog', 'host.setup.start', 'host.setup.read',
  'host.setup.answer', 'host.setup.cancel', 'host.setup.open_link', ...(scenario === 'old' ? [] : ['host.subscriptions'])];
const mutating = new Set(['host.setup.start', 'host.setup.answer', 'host.setup.cancel', 'host.setup.open_link']);
const uuidv7 = /^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

let job;
const jobView = () => ({ id: job.id, kind: 'login', state: job.state, message: job.message, ...(job.prompt ? { prompt: job.prompt } : {}), ...(job.links ? { links: job.links } : {}) });

function handle(request, greeted) {
  if (!greeted && request.op !== 'hello') return { error: 'forbidden' };
  if (mutating.has(request.op) && !uuidv7.test(request.id)) return { error: 'invalid_request' };
  switch (request.op) {
    case 'hello':
      return { result: { attachmentId: 'a1', principal: 'local:1000:production', daemonVersion: '0.9.0', protocol: 1, identity,
        composition: { managerPackage: '@felan-ai/felan', managerVersion: '0.41.0', providerDigest: 'x', configDigest: 'y' }, operations, interactionKinds: [] } };
    case 'host.status':
      return { result: { state: 'ready', identity, daemonVersion: '0.9.0', protocol: 1, composition: { managerPackage: '@felan-ai/felan', managerVersion: '0.41.0', providerDigest: 'x', configDigest: 'y' },
        active: { sessions: 5, runs: 2, work: 3, attachments: 1, workByKind: { sessions: 2, processes: 1, interactions: scenario === 'waiting' ? 1 : 0, providers: 0 } }, setupNeeds: [] } };
    case 'sessions.list': {
      // Paged like the daemon's: a cursor while more remain.
      const start = request.params.cursor ? Number(request.params.cursor) : 0;
      const end = start + (request.params.limit ?? 100);
      return { result: { entries: sessions.slice(start, end), ...(end < sessions.length ? { cursor: String(end) } : {}) } };
    }
    case 'host.subscriptions':
      return scenario === 'old' ? { error: 'unavailable' } : { result: { subscriptions: subscriptions() } };
    case 'host.setup.catalog':
      return { result: catalog() };
    case 'host.setup.start':
      job = { id: 'job-1', state: 'waiting', message: 'Starting provider sign-in…', reads: 0,
        prompt: { id: 'p1', kind: 'select', message: 'Select OpenAI Codex login method:', choices: [{ id: 'browser', label: 'Browser login (default)' }, { id: 'device_code', label: 'Device code login (headless)' }] } };
      return { result: jobView() };
    case 'host.setup.answer':
      if (!job || job.prompt?.id !== request.params.promptId) return { error: 'already_resolved' };
      job.answer = request.params.text;
      delete job.prompt;
      job.state = 'running';
      job.message = 'A browser window should open. Complete login to finish.';
      job.links = [{ label: 'A browser window should open. Complete login to finish.', url: 'https://auth.openai.com/oauth/authorize?fake=1', autoOpen: true }];
      return { result: {} };
    case 'host.setup.read':
      if (!job) return { error: 'not_found' };
      if (job.state === 'running' && ++job.reads >= 3) {
        job.state = 'completed';
        job.message = 'Authentication saved.';
        codexSignedIn = true;
      }
      return { result: jobView() };
    case 'host.setup.open_link':
      job.opened = (job.opened ?? 0) + 1;
      return { result: {} };
    case 'host.setup.cancel':
      if (job) { job.state = 'cancelled'; job.message = 'Setup cancelled.'; delete job.prompt; }
      return { result: {} };
    default:
      return { error: 'unavailable' };
  }
}

const server = net.createServer(connection => {
  let buffer = '';
  let greeted = false;
  connection.on('data', chunk => {
    buffer += chunk;
    let newline;
    while ((newline = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, newline);
      buffer = buffer.slice(newline + 1);
      let request;
      try { request = JSON.parse(line); } catch { continue; }
      const answer = handle(request, greeted);
      if (request.op === 'hello' && answer.result) greeted = true;
      const reply = answer.error
        ? { v: 1, re: request.id, outcome: 'rejected', error: { code: answer.error, message: answer.error, retryable: false } }
        : { v: 1, re: request.id, outcome: 'accepted', result: answer.result };
      connection.write(JSON.stringify(reply) + '\n');
      if (process.env.FAKE_DAEMON_LOG) console.error(`${request.op} ${request.id} -> ${reply.outcome}`);
    }
  });
  connection.on('error', () => {});
});

const shutdown = () => {
  server.close();
  if (directory) rmSync(directory, { recursive: true, force: true });
  process.exit(0);
};
process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);
server.listen(socketPath, () => console.log(`FELAN_BAR_SOCKET=${socketPath}`));
