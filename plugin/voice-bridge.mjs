// Felan voice/control v1. Keep this adapter independent of private packages.
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { lstatSync, realpathSync } from 'node:fs';
import { createConnection } from 'node:net';
import { homedir, tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';

const MAX_FRAME = 256 * 1024;
const MAX_PENDING = 64;
const STARTUP_MS = 10_000;
const fields = (value, ...keys) => value !== null && typeof value === 'object'
  && !Array.isArray(value) && Object.keys(value).every(key => keys.includes(key));
const optionalString = value => value === undefined || typeof value === 'string';
const identifier = value => typeof value === 'string' && value.length > 0
  && Buffer.byteLength(value) <= 256 && !/[\s\u0000-\u001f\u007f-\u009f]/u.test(value);
const text = (value, limit) => value.replace(/[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/gu, ' ')
  .slice(0, limit).replace(/[\ud800-\udbff]$/u, '');

function pathStat(path) {
  try { return lstatSync(path); }
  catch (error) { if (error.code !== 'ENOENT') throw new Error('Cannot inspect voice control endpoint.'); }
}

function endpoint(agentDir) {
  let directory = join(agentDir, 'voice');
  let path = join(directory, 'control.sock');
  const limit = process.platform === 'darwin' ? 103 : 107;
  if (Buffer.byteLength(path) > limit) {
    const hash = createHash('sha256').update(agentDir).digest('hex').slice(0, 16);
    directory = resolve(tmpdir(), `fv-${hash}`);
    path = join(directory, 'c.sock');
    if (Buffer.byteLength(path) > limit) throw new Error('Voice control socket path is too long.');
  }
  return { directory, path };
}

// Match the installed endpoint.js checks, without creating or unlinking anything.
function available({ directory, path }) {
  const dir = pathStat(directory);
  if (!dir) return false;
  const uid = process.geteuid();
  if (!dir.isDirectory() || dir.uid !== uid || (dir.mode & 0o077))
    throw new Error('Voice control directory must be owned, private and not a symlink.');
  for (let parent = realpathSync(dirname(directory));; parent = dirname(parent)) {
    const stat = lstatSync(parent);
    if (!stat.isDirectory() || (stat.uid !== uid && stat.uid !== 0)
      || ((stat.mode & 0o022) && !(stat.mode & 0o1000)))
      throw new Error('Untrusted voice control directory ancestor.');
    if (parent === dirname(parent)) break;
  }
  const socket = pathStat(path);
  if (socket && (!socket.isSocket() || socket.uid !== uid))
    throw new Error('Voice control endpoint must be an owned Unix socket.');
  return Boolean(socket);
}

function frames(onFrame) {
  const pending = Buffer.allocUnsafe(MAX_FRAME);
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let size = 0;
  return {
    push(chunk) {
      for (let start = 0; start < chunk.length;) {
        const newline = chunk.indexOf(10, start);
        const end = newline === -1 ? chunk.length : newline;
        const total = size + end - start;
        if (total >= MAX_FRAME) throw new Error('Voice frame exceeds 256 KiB.');
        chunk.copy(pending, size, start, end);
        size = total;
        if (newline === -1) return;
        let value;
        try { value = JSON.parse(decoder.decode(pending.subarray(0, size))); }
        catch { throw new Error('Invalid voice JSON frame.'); }
        size = 0;
        if (onFrame(value) === false) return;
        start = newline + 1;
      }
    },
    end() { if (size) throw new Error('Incomplete voice JSON frame.'); },
  };
}

const delivery = value => value === 'immediate' || value === 'after-you-speak';
const languageId = value => typeof value === 'string' && /^[a-z]{2,3}(?:-[a-zA-Z0-9]{2,8})*$/.test(value) && value.length <= 32;
const optionId = value => typeof value === 'string' && value.trim() !== '' && value.length <= 256 && text(value, 256) === value;

// Choices arrive asynchronously, and are absent on older v1 engines. Keep the
// terminal shortcut and any non-display settings out of the panel.
function preferences(settings, choices) {
  if (settings !== undefined && (!fields(settings, 'provider', 'model', 'key', 'voice', 'language', 'updates')
    || !identifier(settings.provider) || !identifier(settings.model) || typeof settings.key !== 'string'
    || !(settings.voice === undefined || optionId(settings.voice))
    || !(settings.language === undefined || languageId(settings.language))
    || !(settings.updates === undefined || delivery(settings.updates))))
    throw new Error('Invalid voice control status.');
  if (choices === undefined) return;
  if (!fields(choices, 'models', 'languages') || !Array.isArray(choices.models) || !Array.isArray(choices.languages)
    || !choices.models.every(row => fields(row, 'model', 'label', 'available', 'reason', 'voices', 'defaultVoice')
      && identifier(row.model) && typeof row.label === 'string' && typeof row.available === 'boolean'
      && optionalString(row.reason) && optionalString(row.defaultVoice) && Array.isArray(row.voices) && row.voices.every(optionId))
    || !choices.languages.every(row => fields(row, 'id', 'label') && languageId(row.id) && typeof row.label === 'string'))
    throw new Error('Invalid voice control choices.');
  if (!settings) return;
  return {
    model: `${settings.provider}/${settings.model}`, provider: text(settings.provider, 128),
    voice: settings.voice ?? '', language: settings.language ?? '', updates: settings.updates ?? 'immediate',
    models: choices.models.slice(0, 64).map(row => ({
      model: row.model, label: text(row.label, 160), available: row.available,
      reason: text(row.reason ?? '', 240), voices: row.voices.slice(0, 128),
    })),
    languages: choices.languages.slice(0, 256).map(row => ({ id: row.id, label: text(row.label, 100) })),
  };
}

function settingCommand(change, prefs) {
  if (!fields(change, 'model', 'voice', 'language', 'updates') || Object.keys(change).length !== 1)
    throw new Error('Invalid voice settings command.');
  if (!prefs) return;
  const [field, value] = Object.entries(change)[0];
  if (field === 'model' && !prefs.models.some(row => row.available && row.model === value)) return;
  if (field === 'updates' && !delivery(value)) return;
  if (field === 'language' && value !== null && !prefs.languages.some(row => row.id === value)) return;
  if (field === 'voice' && value !== null) {
    const model = prefs.models.find(row => row.model === prefs.model);
    if (!model?.available || !model.voices.includes(value)) return;
    // On a fresh profile Felan infers the model, but doesn't read a saved
    // voice until a model is saved as well. Pin the model this voice belongs to.
    return { type: 'settings', settings: { model: model.model, voice: value } };
  }
  return { type: 'settings', settings: change };
}

function command(value) {
  if (fields(value, 'type', 'settings') && value.type === 'settings') return value;
  if (fields(value, 'type', 'action') && value.type === 'key'
    && ['down', 'up'].includes(value.action)) return value;
  if (fields(value, 'type') && ['call.start', 'call.end'].includes(value.type)) return value;
  if (fields(value, 'type', 'session') && value.type === 'focus'
    && (value.session === undefined || identifier(value.session))) return value;
  throw new Error('Invalid voice command.');
}

function statusFrame(frame) {
  const value = frame?.status;
  if (!fields(frame, 'type', 'status') || frame.type !== 'status'
    || !fields(value, 'phase', 'mode', 'micMuted', 'settings', 'choices', 'focus', 'sessions', 'captions', 'error', 'notice')
    || !['off', 'connecting', 'listening', 'speaking'].includes(value.phase)
    || !['idle', 'push-to-talk', 'call'].includes(value.mode) || typeof value.micMuted !== 'boolean'
    || !(value.focus === undefined || identifier(value.focus))
    || !optionalString(value.error) || !optionalString(value.notice)
    || !Array.isArray(value.sessions) || !Array.isArray(value.captions))
    throw new Error('Invalid voice control status.');
  const prefs = preferences(value.settings, value.choices);
  for (const session of value.sessions) {
    if (!fields(session, 'session', 'title', 'state', 'detail') || !identifier(session.session)
      || typeof session.title !== 'string' || !optionalString(session.detail)
      || !['idle', 'working', 'waiting'].includes(session.state))
      throw new Error('Invalid voice control session.');
  }
  for (const caption of value.captions) {
    if (!fields(caption, 'id', 'speaker', 'text', 'final') || !identifier(caption.id)
      || !['user', 'felan', 'action'].includes(caption.speaker)
      || typeof caption.text !== 'string' || typeof caption.final !== 'boolean')
      throw new Error('Invalid voice control caption.');
  }
  return {
    phase: value.phase, mode: value.mode, micMuted: value.micMuted,
    ...(prefs ? { preferences: prefs } : {}),
    ...(value.focus !== undefined ? { focus: value.focus } : {}),
    sessions: value.sessions.slice(0, 64).map(session => ({
      session: session.session, title: text(session.title, 160), state: session.state,
      ...(session.detail !== undefined ? { detail: text(session.detail, 240) } : {}),
    })),
    captions: value.captions.slice(-16).map(caption => ({
      id: caption.id, speaker: caption.speaker, text: text(caption.text, 2048), final: caption.final,
    })),
    ...(value.error !== undefined ? { error: text(value.error, 1000) } : {}),
    ...(value.notice !== undefined ? { notice: text(value.notice, 1000) } : {}),
  };
}

function run() {
  let socket;
  let ready = false;
  let stopped = false;
  let held = false;
  // Protocol v1 has no call IDs: ownership follows observed state plus our own start/end commands.
  let ownCall = false;
  let inCall = false;
  let windowCommands = false;
  let prefs;
  let retryTimer;
  const pending = [];
  const startupTimer = setTimeout(() => stop('Voice engine startup timed out after 10000 ms.'), STARTUP_MS);

  function writeCommand(value) {
    if (!socket || socket.destroyed || !socket.writable) throw new Error('Voice control is not writable.');
    const line = JSON.stringify({ type: 'command', command: value }) + '\n';
    if (socket.writableLength + Buffer.byteLength(line) > 2 * MAX_FRAME)
      throw new Error('Voice command output limit exceeded.');
    socket.write(line);
    // QML owns tap/hold classification. Prevent the engine treating two short holds as a double-tap.
    if (value.type === 'key' && value.action === 'up' && windowCommands)
      writeCommand({ type: 'key', action: 'cancel' });
  }

  function dispatch(value) {
    if (value.type === 'settings') {
      const update = settingCommand(value.settings, prefs);
      if (update) writeCommand(update);
      else emit({ type: 'settings.error', error: 'That voice option is no longer available.' });
      return;
    }
    writeCommand(value);
    if (value.type === 'key') held = value.action === 'down';
    if (value.type === 'call.start') {
      if (!inCall) ownCall = true;
      inCall = true;
    }
    if (value.type === 'call.end') inCall = ownCall = false;
  }

  function emit(value) {
    const line = JSON.stringify(value) + '\n';
    const bytes = Buffer.byteLength(line);
    if (bytes >= MAX_FRAME) throw new Error('Voice status frame exceeds 256 KiB.');
    if (process.stdout.writableLength + bytes > 2 * MAX_FRAME)
      throw new Error('Voice status output limit exceeded.');
    process.stdout.write(line);
  }

  function stop(error) {
    if (stopped) return;
    stopped = true;
    process.exitCode = error ? 1 : 0;
    clearTimeout(startupTimer);
    clearTimeout(retryTimer);
    process.stdin.destroy();
    if (ready) {
      try {
        if (held) writeCommand({ type: 'key', action: 'up' });
        if (ownCall) writeCommand({ type: 'call.end' });
      } catch { /* A disconnected engine cannot accept cleanup. Never stop the shared process. */ }
    }
    if (socket && !socket.destroyed) socket.end(() => socket.destroy());
    if (!process.stdout.destroyed && process.stdout.writable)
      process.stdout.end(error ? JSON.stringify({ type: 'error', error }) + '\n' : undefined);
    // Broken consumers and uncooperative peers must not keep this stdio adapter alive.
    setTimeout(() => process.exit(process.exitCode), 500).unref();
  }

  const input = frames(value => {
    if (stopped) return false;
    const valid = command(value);
    if (ready) dispatch(valid);
    else {
      if (pending.length >= MAX_PENDING) throw new Error('Too many pending voice commands.');
      pending.push(valid);
    }
  });
  process.stdin.on('data', chunk => { try { input.push(chunk); } catch (error) { stop(error.message); } });
  process.stdin.on('end', () => {
    if (stopped) return;
    try { input.end(); } catch (error) { stop(error.message); return; }
    // The panel has gone away. Never replay a queued start after it closes.
    stop();
  });
  process.stdin.on('error', () => stop('Voice command input failed.'));
  process.stdout.on('error', () => stop('Voice status output failed.'));
  process.once('SIGINT', () => stop());
  process.once('SIGTERM', () => stop());

  function connect(target) {
    try { if (!available(target)) return Promise.resolve(false); }
    catch (error) {
      if (error.code) throw new Error('Cannot inspect voice control endpoint.');
      throw error;
    }
    return new Promise((resolveConnection, reject) => {
      let connected = false;
      let hello = false;
      let initial = false;
      let missing = false;
      const peer = socket = createConnection(target.path);
      function invalid(message) {
        if (initial) stop(message);
        else {
          reject(new Error(message));
          peer.destroy();
        }
      }
      peer.once('connect', () => {
        connected = true;
        peer.write('{"type":"hello","protocol":1}\n');
      });
      const incoming = frames(frame => {
        if (stopped) return false;
        if (!hello) {
          if (!fields(frame, 'type', 'protocol', 'build') || frame.type !== 'hello' || frame.protocol !== 1
            || !(frame.build === undefined || (typeof frame.build === 'string' && frame.build.length <= 256)))
            throw new Error('Expected voice control hello (protocol 1).');
          hello = true;
          windowCommands = frame.build?.endsWith('-window') === true;
          return;
        }
        const current = statusFrame(frame);
        prefs = current.preferences;
        inCall = current.mode === 'call';
        if (!inCall) ownCall = false;
        emit({ type: 'status', status: current });
        if (!initial) {
          initial = true;
          resolveConnection(true);
        }
      });
      peer.on('data', chunk => { try { incoming.push(chunk); } catch (error) { invalid(error.message); } });
      peer.on('error', error => {
        if (!connected && ['ENOENT', 'ECONNREFUSED'].includes(error.code)) {
          missing = true;
          resolveConnection(false);
        } else invalid(connected ? 'Voice engine disconnected.' : 'Voice control connection failed.');
      });
      peer.once('close', () => {
        if (!stopped && !missing) invalid(initial ? 'Voice engine disconnected.' : 'Voice control disconnected before the initial status.');
      });
    });
  }

  async function start() {
    if (process.platform === 'win32' || typeof process.geteuid !== 'function')
      throw new Error('Voice bridge requires owned Unix sockets.');
    const agentDir = resolve(process.env.FELAN_AGENT_DIR ?? join(homedir(), '.felan'));
    if (agentDir.includes('\0')) throw new Error('Invalid voice agent directory.');
    const target = endpoint(agentDir);
    let launched = false;
    while (!stopped) {
      if (await connect(target)) {
        if (stopped) return;
        ready = true;
        clearTimeout(startupTimer);
        for (const value of pending) dispatch(value);
        pending.length = 0;
        return;
      }
      if (stopped) return;
      if (!launched) {
        launched = true;
        const executable = process.argv[2] ?? 'felan';
        if (!executable || executable.includes('\0')) throw new Error('Invalid Felan executable.');
        const child = spawn(executable, ['voice', '--background'], {
          detached: true, stdio: 'ignore', env: { ...process.env, FELAN_AGENT_DIR: agentDir },
        });
        child.once('error', () => stop('Could not launch Felan voice; check the Felan executable.'));
        child.once('exit', (code, signal) => {
          if (!ready && !stopped && (code !== 0 || signal)) stop('Felan voice exited before becoming ready.');
        });
        child.unref();
      }
      await new Promise(done => { retryTimer = setTimeout(done, 50); });
    }
  }
  start().catch(error => stop(error.message));
}

run();
