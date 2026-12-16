#!/usr/bin/env node
// Audio-free voice/control v1 peer. Only the isolated QML harness may launch it.
import { appendFileSync, chmodSync, mkdirSync, readFileSync, unlinkSync } from 'node:fs';
import { createServer } from 'node:net';
import { join, resolve } from 'node:path';

const agentDir = resolve(process.env.FELAN_AGENT_DIR ?? '.');
const root = process.env.FELAN_BAR_FIXTURE;
if (!root || readFileSync(join(root, 'fixture'), 'utf8') !== process.env.FELAN_BAR_RUN_ID
  || agentDir !== join(root, 'agent') || process.argv.slice(2).join(' ') !== 'voice --background')
  throw new Error('Fake Voice requires an isolated QML fixture and voice --background.');

const log = (event, data = {}) => appendFileSync(join(root, 'voice.jsonl'), JSON.stringify({ event, ...data }) + '\n');
appendFileSync(join(root, 'pids.jsonl'), JSON.stringify({ role: 'voice', pid: process.pid }) + '\n');
log('launch', { args: process.argv.slice(2), agentDir });
const scenario = process.env.FELAN_BAR_SCENARIO;
const directory = join(agentDir, 'voice');
const path = join(directory, 'control.sock');
mkdirSync(directory, { recursive: true, mode: 0o700 });
chmodSync(directory, 0o700);

let state = {
  phase: 'off', mode: 'idle', micMuted: true, focus: 's4',
  settings: { provider: 'fixture', model: 'fake', key: 'never-display-fixture-key' },
  choices: {
    models: [
      { model: 'fixture/fake', label: 'Fixture Live', available: true, voices: ['cove', 'maple', 'juniper'], defaultVoice: 'cove' },
      { model: 'fixture/other', label: 'Other model', available: true, voices: [] },
      { model: 'offline/fake', label: '<b>Unavailable</b>', available: false, reason: 'Sign in to use this model.', voices: [] },
    ],
    languages: [{ id: 'bg', label: 'Bulgarian' }, { id: 'en', label: 'English' }, { id: 'fr', label: 'French' }],
  },
  sessions: [
    { session: 's1', title: 'Waiting session', state: 'waiting' },
    { session: 's4', title: '<b>Voice title</b>', state: 'idle' },
  ], captions: [],
};
let starts = 0;
let connections = 0;
let timer;
const peers = new Set();
const send = (peer, frame) => { if (!peer.destroyed) peer.write(JSON.stringify(frame) + '\n'); };
function publish() {
  log('status', { status: state });
  for (const peer of peers) if (peer.greeted) send(peer, { type: 'status', status: state });
}
function command(value) {
  log('command', { command: value });
  if (value.type === 'focus' && state.sessions.some(row => row.session === value.session)) state.focus = value.session;
  else if (value.type === 'settings') {
    const change = value.settings;
    if (change.language === 'fr') state.error = 'Could not save <i>French</i>.';
    else {
      delete state.error;
      if (change.model) {
        const model = state.choices.models.find(row => row.available && row.model === change.model);
        if (!model) throw new Error('Unlisted model');
        [state.settings.provider, state.settings.model] = model.model.split('/');
        if (!model.voices.includes(state.settings.voice)) delete state.settings.voice;
      }
      for (const key of ['voice', 'language', 'updates']) {
        if (change[key] === null) delete state.settings[key];
        else if (change[key] !== undefined) state.settings[key] = change[key];
      }
      if (state.phase !== 'off' && !change.updates) state.notice = 'Voice settings saved for the next call.';
    }
  }
  else if (value.type === 'call.end') {
    clearTimeout(timer);
    state = { ...state, phase: 'off', mode: 'idle', micMuted: true };
  } else if (value.type === 'call.start' || value.type === 'key' && value.action === 'down') {
    starts++;
    const failed = scenario === 'voice-error' && starts === 1;
    const slow = scenario === 'voice-race';
    state = { ...state, phase: failed ? 'off' : slow ? 'connecting' : 'listening',
      mode: failed ? 'idle' : value.type === 'call.start' ? 'call' : 'push-to-talk', micMuted: failed || slow,
      error: failed ? 'Fixture provider failed. Try again.' : '',
      captions: [
        { id: 'c1', speaker: 'user', text: '<b>Hello</b> & goodbye', final: true },
        { id: 'c2', speaker: 'felan', text: 'Ready to help.', final: false },
        { id: 'c3', speaker: 'action', text: 'Focused the session.', final: true },
      ] };
    clearTimeout(timer);
    timer = setTimeout(() => {
      state = { ...state, phase: 'speaking',
        captions: state.captions.map(row => row.id === 'c2' ? { ...row, text: 'Ready <i>literally</i>.', final: true } : row) };
      publish();
    }, slow ? 900 : 100);
    if (failed) clearTimeout(timer);
  } else if (value.type === 'key' && value.action === 'up') {
    if (state.mode !== 'call') state = { ...state, mode: 'idle', micMuted: true };
  } else if (!(value.type === 'key' && value.action === 'cancel')) throw new Error('Unexpected fixture command');
  publish();
}

const server = createServer(peer => {
  peers.add(peer);
  const connection = ++connections;
  log('connect', { connection });
  let buffer = '';
  let initial;
  peer.on('data', chunk => {
    buffer += chunk;
    for (;;) {
      const end = buffer.indexOf('\n');
      if (end < 0) break;
      const frame = JSON.parse(buffer.slice(0, end));
      buffer = buffer.slice(end + 1);
      if (!peer.greeted) {
        if (frame.type !== 'hello' || frame.protocol !== 1) throw new Error('Expected voice v1 hello');
        log('hello', { connection, frame });
        // The second race connection tests release while waiting for initial status,
        // independently of the first connection's delayed engine start.
        initial = setTimeout(() => {
          peer.greeted = true;
          send(peer, { type: 'hello', protocol: 1, build: '0.44.5+fixture-window' });
          send(peer, { type: 'status', status: state });
        }, scenario === 'voice-race' && connection === 2 ? 900 : 0);
      } else {
        if (frame.type !== 'command') throw new Error('Expected wrapped voice command');
        command(frame.command);
      }
    }
  });
  peer.on('error', () => {});
  peer.on('close', () => { clearTimeout(initial); peers.delete(peer); log('disconnect', { connection }); });
});

function shutdown() {
  clearTimeout(timer);
  log('shutdown', { status: state, peers: peers.size });
  for (const peer of peers) peer.destroy();
  server.close(() => { try { unlinkSync(path); } catch (error) { if (error.code !== 'ENOENT') throw error; } });
}
process.once('SIGTERM', shutdown);
process.once('SIGINT', shutdown);
server.listen(path, () => log('listening'));
