// The panel's decisions, run under Node: `node --test tests/`.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

// Model.js is a QML JavaScript library; without its pragma it is plain script.
const source = readFileSync(new URL('../plugin/Model.js', import.meta.url), 'utf8').replace(/^\.pragma library\s*$/m, '');
const Model = vm.createContext({});
vm.runInContext(source, Model);

const plain = value => JSON.parse(JSON.stringify(value));

test('uuidv7 has the version, variant and timestamp the daemon checks', () => {
  const now = Date.UTC(2026, 10, 28, 7, 0, 0);
  const id = Model.uuidv7(now, () => 0.99);
  assert.match(id, /^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
  assert.equal(parseInt(id.replace(/-/g, '').slice(0, 12), 16), now);
});

test('clean strips control characters and bounds length', () => {
  assert.equal(Model.clean('a\u0000b\n\tc'), 'a b c');
  assert.equal(Model.clean('x'.repeat(300), 10), 'xxxxxxxxx…');
  assert.equal(Model.clean(undefined), '');
});

test('daemon status JSON gives the socket path; anything else is refused', () => {
  const status = Model.parseDaemonStatus('{"running":true,"endpoint":"/tmp/felan-1000-daemon-v1/production/ipc.sock","clientVersion":"0.41.0","daemonVersion":"0.9.0"}\n');
  assert.equal(status.endpoint, '/tmp/felan-1000-daemon-v1/production/ipc.sock');
  assert.equal(status.running, true);
  assert.equal(Model.parseDaemonStatus('Daemon 0.8.6: ready'), null);
  assert.equal(Model.parseDaemonStatus('{"endpoint":"relative/ipc.sock"}'), null);
});

test('update check JSON', () => {
  assert.deepEqual(plain(Model.parseUpdateCheck('{"current":"0.40.9","latest":"0.41.0","updateAvailable":true,"command":"felan update"}')),
    { current: '0.40.9', latest: '0.41.0', available: true, command: 'felan update' });
  assert.equal(Model.parseUpdateCheck('{"error":"offline"}'), null);
});

const entry = (session, extra = {}) => ({
  session, root: session, cwd: '/home/me/Work', title: `Session ${session}`, state: 'open',
  lastActivity: 1000, run: { state: 'idle' }, model: { provider: 'claude-code', id: 'claude-opus-5-5' }, ...extra,
});

test('sessions: one row per root, subagents counted, waiting then running first', () => {
  const rows = Model.sessionRows([
    entry('a', { lastActivity: 5000 }),
    entry('b', { lastActivity: 4000, run: { state: 'running' } }),
    entry('b1', { root: 'b', parent: 'b', lastActivity: 4500, run: { state: 'running' } }),
    entry('c', { lastActivity: 3000 }),
    entry('c1', { root: 'c', parent: 'c', run: { state: 'waiting' } }),
    entry('orphan', { root: 'gone' }),
  ], '/home/me');
  assert.deepEqual(plain(rows.map(r => [r.session, r.state, r.subagents])), [['c', 'waiting', 1], ['b', 'running', 1], ['a', 'idle', 0]]);
  assert.equal(rows[0].place, '~/Work');
  assert.equal(rows[1].lastActivity, 4500);
  assert.equal(Model.barState(true, rows), 'attention');
  assert.equal(Model.barState(true, rows.slice(1)), 'busy');
  assert.equal(Model.barState(true, rows.slice(2)), 'idle');
  assert.equal(Model.barState(false, rows), 'off');
});

test('session titles from the daemon are treated as plain, bounded text', () => {
  const [row] = Model.sessionRows([entry('a', { title: '<img src="https://example.invalid/x">\nhi' })], '/home/me');
  assert.equal(row.title, '<img src="https://example.invalid/x"> hi');
});

test('search: every word in the title or the folder, in order, bounded', () => {
  const rows = Model.sessionRows([
    entry('a', { title: 'Touchpad drag', cwd: '/home/me', lastActivity: 3000 }),
    entry('b', { title: 'Plan the daemon menu', cwd: '/home/me/Work/felan', lastActivity: 2000 }),
    entry('c', { title: 'Install the design system', cwd: '/home/me/Work/felan', lastActivity: 1000 }),
  ], '/home/me', 0);
  const ids = result => result.rows.map(r => r.session).join(',');
  assert.equal(ids(Model.searchSessions(rows, '')), 'a,b,c');
  assert.equal(ids(Model.searchSessions(rows, 'TOUCHPAD')), 'a');
  assert.equal(ids(Model.searchSessions(rows, 'felan  the')), 'b,c');
  assert.equal(ids(Model.searchSessions(rows, '~/work design')), 'c');
  assert.equal(Model.searchSessions(rows, 'nothing').total, 0);
  const bounded = Model.searchSessions(rows, 'a', 2);
  assert.equal(ids(bounded), 'a,b');
  assert.equal(bounded.total, 3);
  assert.equal(Model.searchSessions(undefined, 'x').total, 0);
});

test('folders: crumbs from home or the root, folded past the limit', () => {
  const crumbs = (path, max) => Model.folderCrumbs(path, '/home/me', max).map(c => `${c.label}=${c.path}`).join(' ');
  assert.equal(crumbs('/home/me'), '~=/home/me');
  assert.equal(crumbs('/home/me/Work/repos'), '~=/home/me Work=/home/me/Work repos=/home/me/Work/repos');
  assert.equal(crumbs('/usr/lib'), '/=/ usr=/usr lib=/usr/lib');
  assert.equal(crumbs('/'), '/=/');
  assert.equal(crumbs('/home/meme'), '/=/ home=/home meme=/home/meme');
  assert.equal(crumbs('/home/me/a/b/c/d/e', 5), '~=/home/me …=/home/me/a/b c=/home/me/a/b/c d=/home/me/a/b/c/d e=/home/me/a/b/c/d/e');
  assert.equal(Model.parentFolder('/home/me'), '/home');
  assert.equal(Model.parentFolder('/home'), '/');
  assert.equal(Model.parentFolder('/'), '/');
  assert.equal(Model.folderUrl('/home/me/a b/#x'), 'file:///home/me/a%20b/%23x');
  assert.equal(Model.folderUrl('/'), 'file:///');
});

test('folders: filtered by name, starting matches first, hidden ones on a dot', () => {
  const entries = ['agate', 'Beta', 'gamma', '.hidden'].map(name => ({ name, path: `/x/${name}` }));
  const names = (query, limit) => Model.filterFolders(entries, query, limit).map(e => e.name).join(',');
  assert.equal(names(''), 'agate,Beta,gamma');
  assert.equal(names('GA'), 'gamma,agate');
  assert.equal(names('.'), '.hidden');
  assert.equal(names('.hid'), '.hidden');
  assert.equal(names('zzz'), '');
  assert.equal(names('', 2), 'agate,Beta');
});

test('host status summary', () => {
  const summary = Model.hostSummary({ state: 'ready', daemonVersion: '0.8.6', composition: { managerVersion: '0.40.9' },
    active: { sessions: 8, runs: 2, work: 3, attachments: 2, workByKind: { sessions: 2, processes: 1, interactions: 1, providers: 0 } }, setupNeeds: [] });
  assert.equal(summary.felanVersion, '0.40.9');
  assert.equal(summary.runs, 2);
  assert.equal(summary.interactions, 1);
});

const claude = (fiveHour, week) => ({
  provider: 'anthropic', modelProvider: 'claude-code', label: 'Claude Plan', updatedAt: 100,
  windows: [{ label: '5h', usedPercent: fiveHour, resetAt: '2026-11-28T10:00:00Z' }, { label: 'Week', usedPercent: week }, { label: 'Extra [on] $1.00', usedPercent: 99 }],
});

test('a tile shows the weekly limit', () => {
  const [tile] = Model.subscriptionTiles([claude(40, 10)], null, []);
  assert.equal(tile.name, 'Claude');
  assert.equal(tile.via, 'Claude Code');
  assert.equal(tile.headline.label, 'Week');
  assert.equal(tile.escalated, false);
  assert.equal(tile.tone, 'normal');
  assert.equal(tile.windows.length, 3);
  assert.equal(tile.windows[0].resetAt, Date.parse('2026-11-28T10:00:00Z'));
});

test('a shorter limit near its end takes the tile, extra usage never does', () => {
  const [tile] = Model.subscriptionTiles([claude(93, 40)], null, []);
  assert.equal(tile.headline.label, '5h');
  assert.equal(tile.escalated, true);
  assert.equal(tile.tone, 'critical');
  const [calm] = Model.subscriptionTiles([claude(80, 85)], null, []);
  assert.equal(calm.headline.label, 'Week');
  assert.equal(calm.tone, 'warn');
});

test('Codex prefixed limits are not the weekly headline', () => {
  const [tile] = Model.subscriptionTiles([{ provider: 'codex', modelProvider: 'openai-codex', label: 'Codex Plan',
    windows: [{ label: '5h', usedPercent: 3 }, { label: 'Week', usedPercent: 18 }, { label: 'GPT-5 Week', usedPercent: 50 }] }], null, []);
  assert.equal(tile.name, 'Codex');
  assert.equal(tile.headline.label, 'Week');
  assert.deepEqual(plain(Model.windowName(tile.windows[2])), { key: 'weekly', count: 0, prefix: 'GPT-5', label: 'GPT-5 Week' });
  assert.deepEqual(plain(Model.windowName(tile.windows[0])), { key: 'hours', count: 5, prefix: '', label: '5h' });
});

const catalog = { providers: [
  { id: 'anthropic', label: 'Anthropic', configured: false, subscription: true, methods: ['oauth', 'api_key'] },
  { id: 'openai-codex', label: 'OpenAI Codex', configured: false, subscription: true, methods: ['oauth'] },
  { id: 'xai', label: 'xAI', configured: false, subscription: true, methods: ['oauth', 'api_key'], oauthLabel: 'Sign in with SuperGrok' },
  { id: 'groq', label: 'Groq', configured: false, subscription: false, methods: ['api_key'] },
] };

test('sign-in tiles for offered providers that are not signed in', () => {
  const tiles = Model.subscriptionTiles([claude(10, 10)], catalog, ['anthropic', 'openai-codex']);
  // Claude through Claude Code counts as Claude: no second Claude tile.
  assert.deepEqual(plain(tiles.map(t => [t.name, t.signedIn])), [['Claude', true], ['Codex', false]]);
  assert.deepEqual(plain(Model.addableProviders(catalog, tiles)), [{ id: 'xai', label: 'Sign in with SuperGrok' }]);
});

test('setup jobs: browser login is picked, links are http(s) only', () => {
  const job = Model.setupJob({ id: 'j1', kind: 'login', state: 'waiting', message: 'Choose',
    prompt: { id: 'p1', kind: 'select', message: 'Select OpenAI Codex login method:', choices: [{ id: 'browser', label: 'Browser login (default)' }, { id: 'device_code', label: 'Device code login (headless)' }] },
    links: [{ label: 'Open', url: 'https://auth.openai.com/x', autoOpen: true }, { label: 'Bad', url: 'file:///etc/passwd' }] });
  assert.equal(Model.browserChoice(job.prompt), 'browser');
  assert.deepEqual(plain(job.links.map(l => l.url)), ['https://auth.openai.com/x']);
  assert.equal(job.done, false);
  assert.equal(Model.setupJob({ id: 'j1', state: 'completed', message: 'Authentication saved.' }).done, true);
});

test('durations use the two largest units', () => {
  assert.deepEqual(plain(Model.durationParts((4 * 24 + 9) * 3600000 + 5 * 60000)), [[4, 'd'], [9, 'h']]);
  assert.deepEqual(plain(Model.durationParts(2 * 3600000 + 36 * 60000)), [[2, 'h'], [36, 'm']]);
  assert.deepEqual(plain(Model.durationParts(41 * 60000)), [[41, 'm']]);
  assert.deepEqual(plain(Model.durationParts(-5)), [[0, 'm']]);
});

test('a session opens in its directory as given, while the shown place is cleaned', () => {
  const [row] = Model.sessionRows([entry('a', { cwd: '/home/me/My  Projects/x' })], '/home/me');
  assert.equal(row.cwd, '/home/me/My  Projects/x');
  assert.equal(row.place, '~/My Projects/x');
  assert.equal(Model.sessionRows([entry('b', { cwd: 'relative' })], '/home/me')[0].cwd, '');
});

test('malformed sign-in data is skipped, keeping the daemon link indexes', () => {
  const job = Model.setupJob({ id: 'j', state: 'running', message: '',
    prompt: { id: 'p', kind: 'select', message: 'Pick', choices: [null, { id: 'browser', label: 'Browser' }] },
    links: [null, { label: 'Open', url: 'https://auth.example/x', autoOpen: true }] });
  assert.equal(Model.browserChoice(job.prompt), 'browser');
  assert.deepEqual(plain(job.links.map(l => l.index)), [1]);
});
