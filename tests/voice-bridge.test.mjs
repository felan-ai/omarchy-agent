// Only private fixture sockets and fake CLIs: never invoke the installed voice engine.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { chmodSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const bridgePath = fileURLToPath(new URL('../plugin/voice-bridge.mjs', import.meta.url));
const baseStatus = (extra = {}) => ({ phase: 'off', mode: 'idle', micMuted: true, sessions: [], captions: [], ...extra });
const hello = build => ({ type: 'hello', protocol: 1, ...(build === undefined ? {} : { build }) });
const status = extra => ({ type: 'status', status: baseStatus(extra) });
const line = value => JSON.stringify(value) + '\n';
const key = action => ({ type: 'key', action });
const wrapped = command => ({ type: 'command', command });

async function until(predicate, message = 'condition', timeout = 3000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    const value = predicate();
    if (value) return value;
    await delay(10);
  }
  assert.fail(`Timed out waiting for ${message}`);
}

function fixtureEndpoint(agentDir, temporary) {
  const direct = join(resolve(agentDir), 'voice', 'control.sock');
  if (Buffer.byteLength(direct) <= (process.platform === 'darwin' ? 103 : 107)) return direct;
  const hash = createHash('sha256').update(resolve(agentDir)).digest('hex').slice(0, 16);
  return join(temporary, `fv-${hash}`, 'c.sock');
}

function fixture(t, { long = false, defaultHome = false } = {}) {
  const root = mkdtempSync(join(tmpdir(), 'fv-test-'));
  const home = join(root, 'home');
  const temporary = join(root, 'tmp');
  mkdirSync(home, { mode: 0o700 });
  mkdirSync(temporary, { mode: 0o700 });
  const agentDir = defaultHome ? join(home, '.felan') : join(root, long ? 'agent-'.repeat(30) : 'agent');
  const path = fixtureEndpoint(agentDir, temporary);
  const processes = [];
  const servers = [];
  const sockets = new Set();
  const env = { ...process.env, HOME: home, TMPDIR: temporary, FELAN_AGENT_DIR: agentDir };
  if (defaultHome) delete env.FELAN_AGENT_DIR;
  t.after(async () => {
    for (const child of processes) {
      if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
    }
    const pidFile = join(root, 'cli.pid');
    if (existsSync(pidFile)) {
      const pid = Number(readFileSync(pidFile, 'utf8'));
      assert.ok(Number.isInteger(pid) && pid > 1);
      try { process.kill(pid, 'SIGTERM'); }
      catch (error) { if (error.code !== 'ESRCH') throw error; }
    }
    for (const socket of sockets) socket.destroy();
    await Promise.all(servers.map(server => new Promise(done => server.close(done))));
    await Promise.all(processes.map(child => child.exitCode !== null || child.signalCode !== null
      ? undefined : new Promise(done => child.once('close', done))));
    rmSync(root, { recursive: true, force: true });
  });

  async function listen(onFrame, { build = '0.44.1+fixture-window', initial = baseStatus(), auto = true } = {}) {
    mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
    const received = [];
    const peers = [];
    const server = createServer(socket => {
      peers.push(socket);
      sockets.add(socket);
      socket.on('error', () => {});
      if (auto) socket.write(line(hello(build)));
      let buffer = '';
      socket.on('data', chunk => {
        buffer += chunk.toString('utf8');
        for (;;) {
          const newline = buffer.indexOf('\n');
          if (newline < 0) break;
          const frame = JSON.parse(buffer.slice(0, newline));
          buffer = buffer.slice(newline + 1);
          received.push(frame);
          if (auto && frame.type === 'hello') socket.write(line({ type: 'status', status: initial }));
          onFrame?.(frame, socket);
        }
      });
    });
    servers.push(server);
    await new Promise((done, reject) => { server.once('error', reject); server.listen(path, done); });
    return { received, peers, server, commands: () => received.filter(frame => frame.type === 'command').map(frame => frame.command) };
  }

  function bridge({ executable = join(root, 'missing-felan'), defaults = false, extraEnv = {} } = {}) {
    const child = spawn(process.execPath, [bridgePath, ...(defaults ? [] : [executable])], {
      env: { ...env, ...extraEnv }, cwd: root, stdio: ['pipe', 'pipe', 'pipe'],
    });
    processes.push(child);
    const output = [];
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', chunk => {
      stdout += chunk.toString('utf8');
      const lines = stdout.split('\n');
      stdout = lines.pop();
      for (const entry of lines) output.push(JSON.parse(entry));
    });
    child.stderr.on('data', chunk => { stderr += chunk; });
    child.stdin.on('error', () => {});
    const closed = new Promise(done => child.once('close', (code, signal) => done({ code, signal })));
    return {
      child, output, closed,
      write: (...values) => child.stdin.write(values.map(line).join('')),
      first: () => until(() => output[0], 'initial bridge output'),
      async exit(code = 0) {
        const result = await closed;
        assert.deepEqual(result, { code, signal: null });
        assert.equal(stdout, '', 'all stdout is newline framed');
        assert.equal(stderr, '', 'diagnostics and CLI output never spill onto stdio');
        return output;
      },
    };
  }

  function fakeCli(mode = 'serve') {
    const executable = join(root, 'fake felan');
    const pidFile = join(root, 'cli.pid');
    const argsFile = join(root, 'cli-args.json');
    const logFile = join(root, 'cli-commands.jsonl');
    // This fake implements only control JSON. It has no audio or daemon dependencies.
    writeFileSync(executable, `#!${process.execPath}
const fs = require('node:fs');
const net = require('node:net');
const path = require('node:path');
const endpoint = ${JSON.stringify(path)};
fs.writeFileSync(${JSON.stringify(argsFile)}, JSON.stringify({ args: process.argv.slice(2), agentDir: process.env.FELAN_AGENT_DIR }));
if (${JSON.stringify(mode)} === 'fail') { console.error('secret CLI diagnostic'); process.exit(17); }
if (${JSON.stringify(mode)} === 'zero') process.exit(0);
fs.writeFileSync(${JSON.stringify(pidFile)}, String(process.pid));
fs.mkdirSync(path.dirname(endpoint), { recursive: true, mode: 0o700 });
if (fs.existsSync(endpoint)) fs.unlinkSync(endpoint);
const initial = ${JSON.stringify(baseStatus())};
const send = (socket, value) => socket.write(JSON.stringify(value) + '\\n');
net.createServer(socket => {
  socket.on('error', () => {});
  send(socket, ${JSON.stringify(hello('0.44.1+fake-window'))});
  let buffer = '';
  socket.on('data', chunk => {
    buffer += chunk;
    for (;;) {
      const end = buffer.indexOf('\\n');
      if (end < 0) break;
      const frame = JSON.parse(buffer.slice(0, end)); buffer = buffer.slice(end + 1);
      if (frame.type === 'hello') send(socket, { type: 'status', status: initial });
      else fs.appendFileSync(${JSON.stringify(logFile)}, JSON.stringify(frame) + '\\n');
    }
  });
}).listen(endpoint);
`, { mode: 0o700 });
    return { executable, argsFile, logFile, pidFile };
  }
  return { root, home, agentDir, path, temporary, env, processes, listen, bridge, fakeCli };
}

test('handshake gates queued commands until the initial status and emits only bounded public fields', async t => {
  const f = fixture(t);
  const engine = await f.listen(undefined, { auto: false });
  const b = f.bridge();
  b.write({ type: 'focus', session: 'session-a' });
  await until(() => engine.received.length, 'client hello');
  assert.deepEqual(engine.received, [hello()]);
  const peer = engine.peers[0];
  // Fragment both JSON and a multibyte character across socket writes.
  peer.write('{"type":"hello","proto');
  peer.write('col":1,"build":"0.44.1+test-window"}\n');
  await delay(30);
  assert.equal(b.output.length, 0);
  assert.equal(engine.commands().length, 0);
  const initial = status({
    focus: 'session-a', settings: { provider: 'private-provider', model: 'private-model', key: 'secret-key', voice: 'private-voice' },
    sessions: Array.from({ length: 70 }, (_, i) => ({ session: `session-${i}`, title: 'é\n' + 'x'.repeat(500), state: 'working', detail: 'd'.repeat(500) })),
    captions: Array.from({ length: 20 }, (_, i) => ({ id: `c-${i}`, speaker: 'felan', text: '\u001b[0m' + 't'.repeat(3000), final: true })),
    error: 'e'.repeat(1500), notice: 'n\u0000otice',
  });
  const bytes = Buffer.from(line(initial));
  const accent = bytes.indexOf(Buffer.from('é'));
  peer.write(bytes.subarray(0, accent + 1));
  peer.write(bytes.subarray(accent + 1));
  const first = await b.first();
  assert.equal(first.type, 'status');
  assert.deepEqual(Object.keys(first.status).sort(), ['captions', 'error', 'focus', 'micMuted', 'mode', 'notice', 'phase', 'sessions']);
  assert.equal(first.status.sessions.length, 64);
  assert.equal(first.status.sessions[0].title.length, 160);
  assert.equal(first.status.sessions[0].detail.length, 240);
  assert.equal(first.status.captions.length, 16);
  assert.equal(first.status.captions[0].id, 'c-4');
  assert.equal(first.status.captions[0].text.length, 2048);
  assert.equal(first.status.error.length, 1000);
  assert.equal(first.status.notice, 'n otice');
  assert.doesNotMatch(JSON.stringify(first), /secret-key|private-|\\u001b/);
  await until(() => engine.commands().length === 1, 'queued command');
  assert.deepEqual(engine.commands(), [{ type: 'focus', session: 'session-a' }]);
  peer.write(line(status({ phase: 'speaking', mode: 'call', micMuted: false })));
  await until(() => b.output.length === 2, 'status update');
  assert.equal(b.output[1].status.phase, 'speaking');
  b.child.stdin.end();
  await b.exit();
  assert.equal(engine.commands().length, 1, 'EOF does not end an externally started call');
});

const settings = { provider: 'fixture', model: 'model', key: 'never-forward', language: 'bg' };
const choices = {
  models: [
    { model: 'fixture/model', label: 'Live', available: true, voices: ['cove', 'ash'], defaultVoice: 'ash' },
    { model: 'fixture/other', label: 'Other', available: true, voices: [] },
    { model: 'other/locked', label: 'Locked', available: false, reason: 'Sign\nin', voices: [] },
  ],
  languages: [{ id: 'bg', label: 'Bulgarian' }, { id: 'fr', label: 'French' }],
};
const setting = settings => ({ type: 'settings', settings });

test('voice choices can arrive late; only supported settings cross the wire, never the terminal key', async t => {
  const f = fixture(t);
  const engine = await f.listen(undefined, { initial: baseStatus({ settings }) });
  const b = f.bridge();
  assert.equal((await b.first()).status.preferences, undefined);
  b.write(setting({ language: 'fr' }));
  await until(() => b.output.length === 2);
  assert.equal(b.output[1].type, 'settings.error');
  engine.peers[0].write(line(status({ settings, choices })));
  await until(() => b.output.length === 3);
  const prefs = b.output[2].status.preferences;
  assert.equal(prefs.model, 'fixture/model');
  assert.equal(prefs.voice, '');
  assert.equal(prefs.updates, 'immediate');
  assert.equal(prefs.language, 'bg');
  assert.equal(prefs.models[2].reason, 'Sign in');
  assert.deepEqual(prefs.languages, choices.languages);
  assert.doesNotMatch(JSON.stringify(b.output), /never-forward/);
  const changes = [{ voice: 'cove' }, { voice: null }, { language: 'fr' }, { language: null },
    { updates: 'after-you-speak' }, { updates: 'immediate' }, { model: 'fixture/other' }];
  b.write(...changes.map(setting));
  await until(() => engine.commands().length === changes.length);
  assert.deepEqual(engine.commands(), [setting({ model: 'fixture/model', voice: 'cove' }), ...changes.slice(1).map(setting)]);
  b.child.stdin.end();
  await b.exit();
});

test('unavailable or stale options cannot interrupt a call or reach the engine', async t => {
  const f = fixture(t);
  const engine = await f.listen(undefined, { initial: baseStatus({ settings, choices }) });
  const b = f.bridge();
  await b.first();
  const invalid = [{ model: 'other/locked' }, { model: 'unknown' }, { voice: 'other' }, { language: 'en' }, { updates: 'always' }];
  b.write({ type: 'call.start' }, ...invalid.map(setting));
  await until(() => b.output.length === 1 + invalid.length);
  assert.ok(b.output.slice(1).every(row => row.type === 'settings.error'));
  assert.deepEqual(engine.commands(), [{ type: 'call.start' }]);
  b.child.stdin.end();
  await b.exit();
});

test('modern engines get cancel immediately after each quick up, so QML holds cannot double-toggle a call', async t => {
  const f = fixture(t);
  let pending = false;
  let double = false;
  let inCall = false;
  const engine = await f.listen(frame => {
    if (frame.type !== 'command' || frame.command.type !== 'key') return;
    if (frame.command.action === 'down') double = pending;
    if (frame.command.action === 'up') {
      if (double) inCall = !inCall;
      pending = true;
    }
    if (frame.command.action === 'cancel') pending = double = false;
  });
  const b = f.bridge();
  await b.first();
  b.write(key('down'));
  await delay(50);
  b.write(key('up'), key('down'));
  await delay(50);
  b.write(key('up'));
  await until(() => engine.commands().length === 6, 'both up/cancel pairs');
  assert.deepEqual(engine.commands(), [key('down'), key('up'), key('cancel'), key('down'), key('up'), key('cancel')]);
  assert.equal(inCall, false);
  b.child.stdin.end();
  await b.exit();
});

test('legacy protocol 1 engines never receive unsupported cancel commands', async t => {
  for (const build of ['0.44.0+legacy', undefined]) {
    await t.test(build ?? 'no advertised build', async t => {
      const f = fixture(t);
      const engine = await f.listen((frame, peer) => {
        if (frame.type === 'hello') peer.write(line(hello(build)) + line(status()));
      }, { auto: false });
      const b = f.bridge();
      await b.first();
      b.write(key('down'), key('up'), key('down'));
      await until(() => engine.commands().length >= 3, 'legacy key pair and held key');
      b.child.stdin.end();
      await b.exit();
      await until(() => engine.commands().length === 4, 'legacy cleanup');
      assert.deepEqual(engine.commands(), [key('down'), key('up'), key('down'), key('up')]);
    });
  }
});

test('EOF releases the held key, clears modern pending gestures, and ends only a call this bridge started', async t => {
  const f = fixture(t);
  const engine = await f.listen();
  const b = f.bridge();
  await b.first();
  b.write(key('down'), { type: 'call.start' });
  await until(() => engine.commands().length === 2, 'held key and owned call');
  b.child.stdin.end();
  await b.exit();
  await until(() => engine.commands().length === 5, 'EOF cleanup');
  assert.deepEqual(engine.commands(), [key('down'), { type: 'call.start' }, key('up'), key('cancel'), { type: 'call.end' }]);
});

test('a redundant call.start never takes ownership of somebody else’s existing call', async t => {
  const f = fixture(t);
  const engine = await f.listen(undefined, { initial: baseStatus({ mode: 'call', phase: 'listening', micMuted: false }) });
  const b = f.bridge();
  await b.first();
  b.write({ type: 'call.start' });
  await until(() => engine.commands().length, 'redundant start');
  b.child.stdin.end();
  await b.exit();
  assert.deepEqual(engine.commands(), [{ type: 'call.start' }]);
});

test('explicit call.end and cleared observed call ownership prevent duplicate EOF hangups', async t => {
  for (const explicit of [true, false]) {
    await t.test(explicit ? 'explicit end' : 'external replacement', async t => {
      const f = fixture(t);
      const engine = await f.listen();
      const b = f.bridge();
      await b.first();
      b.write({ type: 'call.start' });
      await until(() => engine.commands().length, 'start');
      if (explicit) {
        b.write({ type: 'call.end' });
        await until(() => engine.commands().length === 2, 'explicit end');
      } else {
        engine.peers[0].write(line(status()) + line(status({ mode: 'call' })));
        await until(() => b.output.length === 3, 'replacement call statuses');
      }
      b.child.stdin.end();
      await b.exit();
      assert.deepEqual(engine.commands(), explicit ? [{ type: 'call.start' }, { type: 'call.end' }] : [{ type: 'call.start' }]);
    });
  }
});

test('SIGTERM performs held-key cleanup without sending shutdown', async t => {
  const f = fixture(t);
  const engine = await f.listen();
  const b = f.bridge();
  await b.first();
  b.write(key('down'));
  await until(() => engine.commands().length, 'held key');
  b.child.kill('SIGTERM');
  await b.exit();
  await until(() => engine.commands().length === 3, 'signal cleanup');
  assert.deepEqual(engine.commands(), [key('down'), key('up'), key('cancel')]);
});

test('ending then immediately starting a call tracks local intent before the next engine status', async t => {
  const f = fixture(t);
  const engine = await f.listen(undefined, { initial: baseStatus({ mode: 'call' }) });
  const b = f.bridge();
  await b.first();
  b.write({ type: 'call.end' }, { type: 'call.start' });
  await until(() => engine.commands().length === 2, 'end/start pair');
  b.child.stdin.end();
  await b.exit();
  await until(() => engine.commands().length === 3, 'owned replacement cleanup');
  assert.deepEqual(engine.commands(), [{ type: 'call.end' }, { type: 'call.start' }, { type: 'call.end' }]);
});

test('closing the panel during startup drops queued microphone intent', async t => {
  const f = fixture(t);
  const engine = await f.listen(undefined, { auto: false });
  const b = f.bridge();
  await until(() => engine.received.length, 'client hello');
  b.write(key('down'), { type: 'call.start' });
  b.child.stdin.end();
  await b.exit();
  assert.deepEqual(engine.commands(), []);
});

test('on-demand fake CLI gets exact background arguments and resolved agent dir, and survives bridge EOF', async t => {
  const f = fixture(t);
  const cli = f.fakeCli();
  const b = f.bridge({ executable: cli.executable });
  await b.first();
  b.write({ type: 'focus' }, key('down'), { type: 'call.start' });
  b.child.stdin.end();
  await b.exit();
  assert.equal(b.output[0].type, 'status');
  assert.deepEqual(JSON.parse(readFileSync(cli.argsFile, 'utf8')), { args: ['voice', '--background'], agentDir: f.agentDir });
  await until(() => existsSync(cli.logFile) && readFileSync(cli.logFile, 'utf8').trim().split('\n').length === 6, 'fake CLI cleanup');
  const received = readFileSync(cli.logFile, 'utf8').trim().split('\n').map(JSON.parse);
  assert.deepEqual(received, [{ type: 'focus' }, key('down'), { type: 'call.start' }, key('up'), key('cancel'), { type: 'call.end' }].map(wrapped));
  assert.doesNotThrow(() => process.kill(Number(readFileSync(cli.pidFile, 'utf8')), 0), 'shared engine is not killed');
});

test('default executable is felan on PATH and missing FELAN_AGENT_DIR uses HOME/.felan', async t => {
  const f = fixture(t, { defaultHome: true });
  const cli = f.fakeCli();
  const bin = join(f.root, 'bin');
  mkdirSync(bin);
  symlinkSync(cli.executable, join(bin, 'felan'));
  const b = f.bridge({ defaults: true, extraEnv: { PATH: bin } });
  await b.first();
  b.child.stdin.end();
  await b.exit();
  assert.equal(JSON.parse(readFileSync(cli.argsFile, 'utf8')).agentDir, join(f.home, '.felan'));
});

test('long agent directories attach through the installed SHA-256 fallback without launching a CLI', async t => {
  const f = fixture(t, { long: true });
  assert.match(f.path, /\/fv-[a-f0-9]{16}\/c\.sock$/);
  const engine = await f.listen();
  const b = f.bridge();
  await b.first();
  b.child.stdin.end();
  await b.exit();
  assert.deepEqual(engine.received, [hello()]);
});

test('stale owned sockets are left to the fake CLI to recover, not removed by the bridge', async t => {
  const f = fixture(t);
  mkdirSync(dirname(f.path), { recursive: true, mode: 0o700 });
  const stale = spawn(process.execPath, ['-e', `require('node:net').createServer().listen(${JSON.stringify(f.path)}, () => console.log('ready'))`], { stdio: ['ignore', 'pipe', 'ignore'] });
  f.processes.push(stale);
  await new Promise(done => stale.stdout.once('data', done));
  const killed = new Promise(done => stale.once('close', done));
  stale.kill('SIGKILL');
  await killed;
  assert.equal(lstatSync(f.path).isSocket(), true);
  const cli = f.fakeCli();
  const b = f.bridge({ executable: cli.executable });
  await b.first();
  b.child.stdin.end();
  await b.exit();
});

test('CLI missing and failing launch are terminal JSON errors without leaking stderr', async t => {
  for (const fail of [false, true]) {
    await t.test(fail ? 'CLI exits nonzero' : 'CLI missing', async t => {
      const f = fixture(t);
      const cli = fail ? f.fakeCli('fail') : undefined;
      const b = f.bridge(cli ? { executable: cli.executable } : {});
      const output = await b.exit(1);
      assert.equal(output.length, 1);
      assert.equal(output[0].type, 'error');
      assert.match(output[0].error, fail ? /exited before becoming ready/ : /Could not launch/);
      assert.doesNotMatch(JSON.stringify(output), /secret/);
    });
  }
});

test('startup and incomplete handshake have a bounded 10-second deadline', { timeout: 15_000 }, async t => {
  // Both independent timeout paths run together, using no real CLI.
  await Promise.all(['no listener', 'no status'].map(async name => {
    const f = fixture(t);
    const cli = f.fakeCli('zero');
    if (name === 'no status') await f.listen(undefined, { auto: false });
    const started = Date.now();
    const b = f.bridge({ executable: cli.executable });
    const output = await b.exit(1);
    assert.match(output.at(-1).error, /startup timed out/);
    assert.ok(Date.now() - started < 13_000);
  }));
});

test('unsafe endpoint directories, symlinks, files and writable ancestors are refused before launching', async t => {
  for (const kind of ['public directory', 'directory symlink', 'socket symlink', 'endpoint file', 'writable ancestor']) {
    await t.test(kind, async t => {
      const f = fixture(t);
      mkdirSync(dirname(f.path), { recursive: true, mode: 0o700 });
      if (kind === 'public directory') chmodSync(dirname(f.path), 0o755);
      if (kind === 'directory symlink') {
        rmSync(dirname(f.path), { recursive: true });
        const target = join(f.root, 'private');
        mkdirSync(target, { mode: 0o700 });
        symlinkSync(target, dirname(f.path));
      }
      if (kind === 'endpoint file') writeFileSync(f.path, 'not a socket');
      if (kind === 'socket symlink') symlinkSync(join(f.root, 'absent.sock'), f.path);
      if (kind === 'writable ancestor') chmodSync(f.agentDir, 0o777);
      const cli = f.fakeCli();
      const b = f.bridge({ executable: cli.executable });
      const output = await b.exit(1);
      assert.equal(output.length, 1);
      assert.equal(output[0].type, 'error');
      assert.match(output[0].error, /directory|ancestor|owned Unix socket/);
      assert.equal(existsSync(cli.argsFile), false);
    });
  }
});

test('untrusted stdin cannot send envelopes, shutdown, window, tap, cancel or malformed focus', async t => {
  const invalid = [
    null, [], {}, wrapped(key('down')), { type: 'shutdown' }, { type: 'window', focused: true },
    key('tap'), key('cancel'), { type: 'focus', session: null }, { type: 'focus', session: 'bad\nname' },
    { type: 'focus', session: 'x'.repeat(257) }, { type: 'call.start', token: 'secret' },
    JSON.parse('{"type":"key","action":"down","__proto__":{"type":"call.start"}}'),
  ];
  for (const value of invalid) {
    await t.test(JSON.stringify(value).slice(0, 70), async t => {
      const f = fixture(t);
      const engine = await f.listen();
      const b = f.bridge();
      await b.first();
      b.write(value);
      const output = await b.exit(1);
      assert.deepEqual(engine.commands(), []);
      assert.deepEqual(output.at(-1), { type: 'error', error: 'Invalid voice command.' });
    });
  }
});

test('stdin frame size, JSON, UTF-8, partial EOF and startup queue are bounded', async t => {
  const cases = [
    ['oversized', Buffer.from('x'.repeat(256 * 1024)), /exceeds/],
    ['invalid JSON', Buffer.from('{secret\n'), /Invalid voice JSON/],
    ['invalid UTF-8', Buffer.from([0xff, 10]), /Invalid voice JSON/],
    ['partial EOF', Buffer.from('{"type":"key"'), /Incomplete/],
    ['pending queue', Buffer.from(line({ type: 'focus' }).repeat(65)), /Too many pending/],
  ];
  for (const [name, bytes, expected] of cases) {
    await t.test(name, async t => {
      const f = fixture(t);
      const engine = await f.listen(undefined, { auto: false });
      const b = f.bridge();
      await until(() => engine.peers.length, 'connection');
      b.child.stdin.end(bytes);
      const output = await b.exit(1);
      assert.match(output.at(-1).error, expected);
      assert.deepEqual(engine.commands(), []);
    });
  }
});

test('malformed hello and untrusted engine traffic are terminal protocol errors', async t => {
  const cases = [
    ['wrong protocol', line({ type: 'hello', protocol: 2 }), /hello/],
    ['status before hello', line(status()), /hello/],
    ['oversized hello build', line(hello('x'.repeat(257))), /hello/],
    ['invalid JSON', '{secret\n', /Invalid voice JSON/],
    ['invalid UTF-8', Buffer.from([0xff, 10]), /Invalid voice JSON/],
    ['oversized frame', 'x'.repeat(256 * 1024), /exceeds/],
    ['bad mode', line(hello()) + line(status({ mode: 'hot-mic' })), /status/],
    ['unknown credential field', line(hello()) + line({ ...status(), token: 'secret' }), /status/],
    ['invalid settings', line(hello()) + line(status({ settings: { token: 'secret' } })), /status/],
    ['invalid language', line(hello()) + line(status({ settings: { ...settings, language: 1 } })), /status/],
    ['invalid voices', line(hello()) + line(status({ choices: { ...choices, models: [{ ...choices.models[0], voices: [null] }] } })), /choices/],
    ['invalid languages', line(hello()) + line(status({ choices: { ...choices, languages: [{ id: 'en', label: 'English', key: 'secret' }] } })), /choices/],
    ['invalid session', line(hello()) + line(status({ sessions: [{ session: 'a', title: 'b', state: 'invalid' }] })), /session/],
    ['invalid caption', line(hello()) + line(status({ captions: [{ id: 'a', speaker: 'other', text: 'secret', final: true }] })), /caption/],
  ];
  for (const [name, traffic, expected] of cases) {
    await t.test(name, async t => {
      const f = fixture(t);
      const engine = await f.listen(undefined, { auto: false });
      const b = f.bridge();
      await until(() => engine.peers.length, 'connection');
      engine.peers[0].write(traffic);
      const output = await b.exit(1);
      assert.equal(output.length, 1);
      assert.equal(output[0].type, 'error');
      assert.match(output[0].error, expected);
      assert.doesNotMatch(output[0].error, /secret/);
    });
  }
});

test('engine exit before or after initial status is terminal, never silently restarted', async t => {
  for (const initial of [false, true]) {
    await t.test(initial ? 'after initial status' : 'before initial status', async t => {
      const f = fixture(t);
      const engine = await f.listen(undefined, { auto: initial });
      const b = f.bridge();
      if (initial) await b.first();
      else await until(() => engine.peers.length, 'connection');
      engine.peers[0].destroy();
      const output = await b.exit(1);
      assert.match(output.at(-1).error, /disconnected/);
      assert.equal(output.filter(frame => frame.type === 'error').length, 1);
      assert.equal(engine.peers.length, 1);
    });
  }
});

test('invalid input after user activation still releases this bridge’s key and call', async t => {
  const f = fixture(t);
  const engine = await f.listen();
  const b = f.bridge();
  await b.first();
  b.write(key('down'), { type: 'call.start' });
  await until(() => engine.commands().length === 2, 'active commands');
  b.write({ type: 'shutdown' });
  await b.exit(1);
  await until(() => engine.commands().length === 5, 'error cleanup');
  assert.deepEqual(engine.commands().slice(2), [key('up'), key('cancel'), { type: 'call.end' }]);
});

test('protocol errors after activation flush cleanup before closing the control socket', async t => {
  const f = fixture(t);
  const engine = await f.listen();
  const b = f.bridge();
  await b.first();
  b.write(key('down'), { type: 'call.start' });
  await until(() => engine.commands().length === 2, 'active commands');
  engine.peers[0].write(line({ type: 'unexpected', credential: 'secret' }));
  const output = await b.exit(1);
  assert.deepEqual(output.at(-1), { type: 'error', error: 'Invalid voice control status.' });
  await until(() => engine.commands().length === 5, 'protocol-error cleanup');
  assert.deepEqual(engine.commands().slice(2), [key('up'), key('cancel'), { type: 'call.end' }]);
});

test('a broken stdout pipe exits and releases the held key without crashing', async t => {
  const f = fixture(t);
  const engine = await f.listen();
  const b = f.bridge();
  await b.first();
  b.write(key('down'));
  await until(() => engine.commands().length === 1, 'held key');
  const closed = new Promise(done => b.child.stdout.once('close', done));
  b.child.stdout.destroy();
  await closed;
  engine.peers[0].write(line(status()));
  await b.exit(1);
  await until(() => engine.commands().length === 3, 'broken-stdout cleanup');
  assert.deepEqual(engine.commands(), [key('down'), key('up'), key('cancel')]);
});
