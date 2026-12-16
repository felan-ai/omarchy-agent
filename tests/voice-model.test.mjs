import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, copyFileSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import vm from 'node:vm';

const source = readFileSync(new URL('../plugin/VoiceModel.js', import.meta.url), 'utf8');
const Model = vm.createContext({});
vm.runInContext(source.replace(/^\.pragma library\s*$/m, ''), Model);
const plain = value => JSON.parse(JSON.stringify(value));
const models = [
  { provider: 'unavailable', id: 'old', label: 'Sign in', available: false, reason: 'Use /login', voices: [] },
  { provider: 'openai-codex', id: 'realtime', label: 'Realtime', available: true, voices: ['alloy', 'ash'], defaultVoice: 'ash' },
  { provider: 'other', id: 'nested/model', label: 'Other', available: true, voices: ['echo'] }
];
const projectedModels = plain(Model.voiceModels({ models }));
const project = config => plain(Model.projectPreferences(Model.voiceConfig({ values: { voice: config } }), projectedModels));

test('voice read projection matches 0.44.5 defaults, pinned models and all 17 protocol languages', () => {
  const prefs = project(undefined);
  assert.deepEqual(prefs, {
    model: 'openai-codex/realtime', provider: 'openai-codex', voice: '', language: '', updates: 'immediate',
    models: projectedModels,
    languages: [
      ['ar', 'Arabic'], ['bg', 'Bulgarian'], ['zh', 'Chinese (Mandarin)'], ['nl', 'Dutch'], ['en', 'English'],
      ['fr', 'French'], ['de', 'German'], ['hi', 'Hindi'], ['it', 'Italian'], ['ja', 'Japanese'], ['ko', 'Korean'],
      ['pl', 'Polish'], ['pt', 'Portuguese'], ['ru', 'Russian'], ['es', 'Spanish'], ['tr', 'Turkish'], ['uk', 'Ukrainian']
    ].map(([id, label]) => ({ id, label }))
  });
  assert.equal(project({ voice: 'alloy' }).voice, '', 'a voice-only config is ignored until the model is pinned');
  const saved = project({ model: 'other/nested/model', voice: 'echo', language: 'bg', updates: 'after-you-speak' });
  assert.equal(saved.model, 'other/nested/model');
  assert.equal(saved.provider, 'other');
  assert.equal(saved.voice, 'echo');
  assert.equal(saved.language, 'bg');
  assert.equal(saved.updates, 'after-you-speak');
  assert.equal(project({ model: 'missing/still-saved' }).model, 'missing/still-saved');
  assert.equal(project({ model: 'unavailable/old' }).model, 'unavailable/old');
  assert.equal(Model.projectPreferences({}, projectedModels.map(row => ({ ...row, available: false }))), null);
});

test('voice read boundaries retain only bounded, sanitized display preferences, never config, keys or unknown fields', () => {
  const secret = 'PRIVATE_SENTINEL';
  const config = Model.voiceConfig({ values: { voice: {
    model: 'openai-codex/realtime', voice: 'alloy', key: secret, unknown: secret
  }, apiKey: secret }, terminal: secret });
  assert.deepEqual(plain(config), { model: 'openai-codex/realtime', voice: 'alloy' });
  const catalog = Model.voiceModels({ models: [{ ...models[1], label: ' Realtime\n\u202e plain ', reason: 'x'.repeat(1000),
    login: secret, billing: secret, unknown: secret }], unknown: secret });
  assert.equal(catalog[0].label, 'Realtime plain');
  assert.equal(catalog[0].reason.length, 240);
  assert.deepEqual(Object.keys(catalog[0]), ['model', 'label', 'available', 'reason', 'voices']);
  assert.doesNotMatch(JSON.stringify(Model.projectPreferences(config, catalog)), /PRIVATE_SENTINEL|defaultVoice|unknown|apiKey|terminal|"key"/);
  assert.deepEqual(plain(Model.voiceConfig({ values: { voice: { key: {} } } })), {}, 'the terminal key is neither retained nor interpreted');
  const prefs = project({});
  prefs.languages[0].label = 'Changed locally';
  assert.equal(project({}).languages[0].label, 'Arabic', 'language rows are not shared mutable state');
});

test('voice read boundary rejects malformed fields, oversized collections and invalid identifiers', () => {
  for (const result of [null, [], {}, { values: [] }, { values: { voice: null } }, { values: { voice: [] } }])
    assert.equal(Model.voiceConfig(result), null, JSON.stringify(result));
  for (const voice of [
    { model: 1 }, { model: 'bare' }, { model: '/model' }, { model: 'provider/' }, { model: 'p//m' }, { model: 'p/has space' },
    { model: 'p/' + 'x'.repeat(256) }, { voice: '' }, { voice: 1 }, { voice: 'bad\u0000voice' }, { voice: 'é'.repeat(65) },
    { language: 'xx' }, { language: null }, { updates: false }, { updates: 'later' }
  ]) assert.equal(Model.voiceConfig({ values: { voice } }), null, JSON.stringify(voice));
  for (const result of [null, [], {}, { models: null }, { models: Array(33).fill(models[1]) }])
    assert.equal(Model.voiceModels(result), null, JSON.stringify(result));
  for (const patch of [
    { provider: '' }, { provider: 'bad/provider' }, { id: 'has space' }, { id: '\ud800' }, { label: 1 },
    { label: 'x'.repeat(257) }, { label: '\u0000' }, { available: 1 }, { reason: {} }, { voices: null },
    { voices: Array(33).fill('ash') }, { voices: ['bad\nvoice'] }, { voices: ['é'.repeat(65)] }
  ]) assert.equal(Model.voiceModels({ models: [{ ...models[1], ...patch }] }), null, JSON.stringify(patch));
});

test('voice edits validate current choices without extending the write API', () => {
  const prefs = project({});
  for (const [field, value] of [['voice', 'ash'], ['voice', ''], ['model', 'other/nested/model'], ['language', 'bg'],
    ['language', ''], ['updates', 'immediate'], ['updates', 'after-you-speak']])
    assert.equal(Model.settingAllowed(prefs, field, value), true, `${field}: ${value}`);
  for (const [field, value] of [['voice', 'echo'], ['model', 'unavailable/old'], ['model', 'missing/model'], ['key', 'f8'],
    ['language', 'xx'], ['language', null], ['updates', '']])
    assert.equal(Model.settingAllowed(prefs, field, value), false, `${field}: ${value}`);
});

test('voice gestures ignore lone taps and recognize double taps through the inclusive 400ms boundary', () => {
  let state = Model.down(Model.initialGesture(), 1000);
  let release = Model.up(state, 1050);
  assert.equal(release.toggle, false);
  state = Model.down(release.state, 1400);
  assert.equal(Model.up(state, 1450).toggle, true);
  state = Model.down(release.state, 1401);
  assert.equal(Model.up(state, 1450).toggle, false);
});

test('voice holds, duplicate downs, unmatched ups and held second taps cannot toggle a call', () => {
  const first = Model.down(Model.initialGesture(), 1000);
  assert.equal(Model.down(first, 1020), first);
  assert.equal(Model.up(Model.initialGesture(), 1100).toggle, false);
  assert.equal(Model.up(first, 1250).toggle, false);
  const second = Model.down(Model.up(first, 1050).state, 1100);
  assert.equal(Model.up(Model.hold(second), 1400).toggle, false);
  assert.equal(Model.up(Model.hold(first), 1100).state.tapAt, null);
});

test('voice status validates phase, mode and microphone state and bounds plain-text captions', () => {
  const value = {
    phase: 'listening', mode: 'idle', micMuted: true, focus: 'one',
    sessions: [{ session: 'one', title: 'The\nproject' }, null],
    captions: Array.from({ length: 20 }, (_, i) => ({ speaker: 'user', text: `${i}:` + 'x'.repeat(2200) })),
    error: 'bad\u0000thing'
  };
  const status = Model.status(value);
  assert.equal(status.sessions.length, 1);
  assert.equal(status.sessions[0].title, 'The project');
  assert.equal(status.captions.length, 12);
  assert.equal(status.captions[0].text.startsWith('8:'), true);
  assert.equal(status.captions[0].text.length, 2000);
  assert.equal(status.error, 'bad thing');
  assert.equal(Model.status({ ...value, phase: 'error' }), null);
  assert.equal(Model.status({ ...value, mode: 'muted' }), null);
  assert.equal(Model.status({ ...value, micMuted: 1 }), null);
  assert.equal(Model.status({ ...value, sessions: null }), null);
});

test('voice focus requires one open waiting session known to the engine and titles follow actual focus', () => {
  const sessions = [{ session: 'one', title: 'Engine title' }, { session: 'two', title: '' }];
  const one = { session: 'one', state: 'waiting' };
  assert.equal(Model.waitingFocus([one], sessions), 'one');
  assert.equal(Model.waitingFocus([one, { session: 'two', state: 'waiting' }], sessions), '');
  assert.equal(Model.waitingFocus([{ ...one, closed: true }], sessions), '');
  assert.equal(Model.waitingFocus([{ ...one, session: 'unknown' }], sessions), '');
  assert.equal(Model.waitingFocus([], sessions), '');
  assert.equal(Model.title('one', sessions, [{ session: 'one', title: 'Daemon title' }]), 'Engine title');
  assert.equal(Model.title('two', sessions, [{ session: 'two', title: 'Fallback' }]), 'Fallback');
  assert.equal(Model.title('unknown', sessions, []), '');
  assert.deepEqual(plain(Model.idleStatus().captions), []);
});

// Every process is an isolated offscreen shell and a local stub, never the
// linked desktop, Felan CLI, control socket or microphone. CI without
// Quickshell still runs the pure model tests above.
const hasQuickshell = spawnSync('quickshell', ['--version'], { stdio: 'ignore' }).status === 0;
const bridgeSource = String.raw`
import { appendFileSync, readFileSync } from 'node:fs';
import readline from 'node:readline';
const log = (event, data = {}) => appendFileSync(process.env.VOICE_LOG, JSON.stringify({ event, ...data, at: Date.now() }) + '\n');
if (process.argv[2] !== '__stub_only__') throw new Error('Unexpected CLI: no real engine is allowed');
const scenario = process.env.VOICE_SCENARIO;
const previous = readFileSync(process.env.VOICE_LOG, 'utf8').split('\n').filter(line => line && JSON.parse(line).event === 'spawn').length;
log('spawn', { argv: process.argv.slice(2) });
let state = { phase: 'off', mode: 'idle', micMuted: true, focus: 'one', sessions: [{ session: 'one', title: 'First' }, { session: 'two', title: 'Second' }], captions: [] };
if (scenario === 'stale-error' || scenario === 'focus-error' || scenario === 'retry-stale-error' && previous) state.error = 'Stub peer failed';
if (scenario === 'initial-live-error') state = { ...state, phase: 'listening', error: 'Stub peer failed' };
if (scenario === 'focus-pending-live') state.phase = 'listening';
if (scenario.startsWith('shared-call')) state = { ...state, phase: 'listening', mode: 'call', micMuted: false };
const prefs = ${JSON.stringify(project({}))};
if (scenario.startsWith('settings-')) state.preferences = structuredClone(prefs);
if (scenario === 'settings-delayed-choices' || scenario === 'settings-no-choices') delete state.preferences;
if (scenario === 'settings-changed-choices') state.preferences.models[1].voices = ['alloy'];
if (scenario === 'settings-changed-model') {
  state.preferences.model = 'other/nested/model';
  state.preferences.models[2].voices = ['ash'];
}
let timer;
const emit = () => console.log(JSON.stringify({ type: 'status', status: state }));
const cold = setTimeout(() => {
  if (scenario === 'error-once' && !previous) {
    console.log(JSON.stringify({ type: 'error', error: 'Stub connection failed' }));
    setTimeout(() => process.exit(1), 20);
  } else if (scenario === 'malformed') console.log('not json');
  else emit();
  if (scenario === 'settings-delayed-choices') timer = setTimeout(() => {
    state.preferences = structuredClone(prefs); log('choices'); emit();
  }, 250);
  if (scenario === 'shared-call-ended') timer = setTimeout(() => {
    state = { ...state, phase: 'off', mode: 'idle', micMuted: true }; emit();
  }, 300);
}, scenario === 'cold' || scenario === 'ready-timeout' ? 1000 : 10);
function close(reason) {
  clearTimeout(cold); clearTimeout(timer);
  state = { ...state, phase: 'off', mode: 'idle', micMuted: true };
  log('closed', { reason, micMuted: state.micMuted });
  process.exit(0);
}
process.on('SIGTERM', () => close('signal'));
process.on('SIGHUP', () => close('signal'));
const input = readline.createInterface({ input: process.stdin });
input.on('close', () => close('eof'));
input.on('line', line => {
  const command = JSON.parse(line);
  log('command', { command });
  clearTimeout(timer);
  if (command.type === 'settings') {
    emit(); // A status with no confirmation must not finish the pending save.
    if (['settings-delay', 'settings-delayed-choices', 'settings-changed-choices'].includes(scenario)) timer = setTimeout(() => {
      for (const [key, value] of Object.entries(command.settings)) state.preferences[key] = value ?? '';
      log('saved'); emit();
    }, 250);
    if (scenario === 'settings-error' || scenario === 'settings-status-error') timer = setTimeout(() => {
      if (scenario === 'settings-status-error') { state.error = 'Stub save rejected'; emit(); }
      else console.log(JSON.stringify({ type: 'settings.error', error: 'Stub save rejected' }));
    }, 100);
    if (scenario === 'settings-bridge-error') timer = setTimeout(() => {
      console.log(JSON.stringify({ type: 'error', error: 'Stub bridge failed' }));
    }, 100);
    if (scenario === 'settings-exit') timer = setTimeout(() => process.exit(2), 100);
    return;
  } else if (command.type === 'focus') {
    if (scenario === 'focus-error') state.error = 'Stub focus failed';
    else if (!scenario.startsWith('focus-pending')) state.focus = command.session;
  }
  else if (command.type === 'call.end') state = { ...state, phase: 'off', mode: 'idle', micMuted: true, error: '' };
  else if (command.type === 'call.start' || command.type === 'key' && command.action === 'down') {
    if (scenario === 'exit') process.exit(2);
    const connecting = scenario === 'peer-slow' || scenario === 'connect-timeout';
    state = { ...state, phase: connecting ? 'connecting' : 'listening',
      mode: command.type === 'call.start' || state.mode === 'call' ? 'call' : 'push-to-talk', micMuted: connecting,
      captions: [{ speaker: 'user', text: 'Hello' }, { speaker: 'felan', text: 'Ready' }], error: '' };
    if (scenario === 'status-error') state.error = 'Stub peer failed';
    if (scenario === 'off-error' || scenario === 'retry-stale-error' && !previous)
      state = { ...state, phase: 'off', mode: 'idle', micMuted: true, error: 'Stub peer failed' };
  } else if (command.type === 'key' && command.action === 'up') {
    if (state.mode !== 'call') {
      state = { ...state, mode: 'idle', micMuted: scenario !== 'mute-timeout' };
      if (state.phase !== 'connecting' && scenario !== 'mute-timeout') timer = setTimeout(() => {
        state = { ...state, phase: 'off', micMuted: true }; emit();
      }, 700);
    }
  } else throw new Error('Command outside the bridge contract');
  emit();
  if (scenario === 'exit-hot') setTimeout(() => process.exit(2), 50);
});
`;

function offscreen(name, steps, { scenario = '', rows = [], fastReads = false, fastTimers = false, after, reloadSteps = [] } = {}) {
  test(name, { skip: !hasQuickshell && 'Quickshell is not installed' }, () => {
    const work = mkdtempSync(join(tmpdir(), 'felan-voice-'));
    try {
      const harness = join(work, 'plugin with spaces');
      const runtime = join(work, 'runtime');
      mkdirSync(harness);
      mkdirSync(runtime);
      chmodSync(runtime, 0o700);
      let controller = readFileSync(new URL('../plugin/Voice.qml', import.meta.url), 'utf8');
      if (fastTimers) controller = controller
        .replace('id: readyDeadline; interval: 15000', 'id: readyDeadline; interval: 300')
        .replace('id: choicesDeadline; interval: 5000', 'id: choicesDeadline; interval: 300')
        .replace('id: readDeadline; interval: 2000', 'id: readDeadline; interval: 300')
        .replace('id: saveDeadline; interval: 8000', 'id: saveDeadline; interval: 300')
        .replace('id: connectDeadline; interval: 45000', 'id: connectDeadline; interval: 600')
        .replace('id: lostPress; interval: 30000', 'id: lostPress; interval: 700')
        .replace('id: muteDeadline; interval: 2000', 'id: muteDeadline; interval: 300');
      writeFileSync(join(harness, 'Voice.qml'), controller);
      copyFileSync(new URL('../plugin/VoiceModel.js', import.meta.url), join(harness, 'VoiceModel.js'));
      writeFileSync(join(harness, 'voice-bridge.mjs'), bridgeSource);
      const logPath = join(work, 'bridge.jsonl');
      writeFileSync(logPath, '');
      writeFileSync(join(harness, 'shell.qml'), `
import QtQuick
import Quickshell
ShellRoot {
  id: root
  property int index: 0
  property var voice: null
  PersistentProperties { id: memory; reloadableId: "voice-test"; property bool reloaded: false }
  QtObject {
    id: felan
    property bool connected: true
    property var operations: ${JSON.stringify(fastReads ? ['host.voice.connect', 'config.get', 'host.voice.models'] : ['host.voice.connect'])}
    property string felanCommand: "__stub_only__"
    property var sessions: ${JSON.stringify(rows)}
    property var requests: []
    function request(op, params, done) {
      root.check(op === "config.get" || op === "host.voice.models", "read-only daemon API")
      root.check(JSON.stringify(params) === (op === "config.get" ? '{"scope":"global"}' : '{}'), "exact read params")
      requests.push({ op: op, params: params, done: done })
    }
    function reply(index, result, error) {
      root.check(!!requests[index], "request exists")
      requests[index].done(result, error || "")
    }
  }
  QtObject { id: replacement; property bool connected: true; property var operations: ["host.voice.connect"]; property var sessions: [] }
  QtObject { id: otherOwner }
  Component { id: controller; Voice { daemon: felan } }
  function configReply(index, config) { felan.reply(index, { values: { voice: config === undefined ? {} : config,
    privateConfig: "PRIVATE_SENTINEL" }, terminal: "PRIVATE_SENTINEL" }) }
  function modelsReply(index, catalog) { felan.reply(index, { models: catalog === undefined ? ${JSON.stringify(models)} : catalog }) }
  function check(ok, label) { if (!ok) { console.error("FAIL: " + label); Qt.quit(); throw new Error(label) } }
  property var steps: [${steps.map(([delay, code, when = 'true']) => `{ delay: ${delay}, ready: function() { return ${when} }, run: function() { ${code} } }`).join(',\n')}]
  property var reloadSteps: [${reloadSteps.map(([delay, code]) => `{ delay: ${delay}, run: function() { ${code} } }`).join(',\n')}]
  function next() {
    if (index === 0 && memory.reloaded) steps = reloadSteps
    if (index >= steps.length) { console.log("VOICE_TEST_OK"); Qt.quit(); return }
    var step = steps[index]
    if (step.ready && !step.ready()) { driver.interval = 10; driver.restart(); return }
    index++
    step.run()
    driver.interval = index < steps.length ? steps[index].delay : 30
    driver.restart()
  }
  Component.onCompleted: {
    voice = controller.createObject(root)
    driver.interval = steps[0].delay
    driver.start()
  }
  Timer { id: driver; onTriggered: root.next() }
}
`);
      const result = spawnSync('quickshell', ['-p', join(harness, 'shell.qml'), '--no-color'], {
        timeout: 12000, encoding: 'utf8', env: {
          ...process.env, QT_QPA_PLATFORM: 'offscreen', QT_QUICK_BACKEND: 'software',
          WAYLAND_DISPLAY: '', DISPLAY: '', XDG_RUNTIME_DIR: runtime,
          XDG_CONFIG_HOME: join(work, 'config'), XDG_CACHE_HOME: join(work, 'cache'),
          VOICE_LOG: logPath, VOICE_SCENARIO: scenario
        }
      });
      const output = result.stdout + result.stderr;
      assert.equal(result.error, undefined, output);
      assert.equal(result.status, 0, output);
      assert.match(output, /VOICE_TEST_OK/, output);
      assert.doesNotMatch(output, /FAIL:|ReferenceError|TypeError|Error loading|Failed to load|Cannot assign|Unable to assign|Binding loop/, output);
      const events = readFileSync(logPath, 'utf8').trim().split('\n').filter(Boolean).map(line => JSON.parse(line));
      if (after) after(events);
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  });
}

const commands = events => events.filter(event => event.event === 'command').map(event => event.command);
const commandTypes = events => commands(events).map(command => command.type === 'key' ? command.action : command.type);

offscreen('offscreen voice: fast settings dispatch both reads immediately and browse without a process or private config', [
  [50, 'voice.showSettings(root); check(felan.requests.length === 2 && !voice._processActive, "parallel reads without a bridge"); modelsReply(1); check(!voice.preferences, "wait for both reads");'],
  [30, 'configReply(0, { model: "other/nested/model", voice: "echo", language: "bg", updates: "after-you-speak", key: "PRIVATE_SENTINEL", extra: "PRIVATE_SENTINEL" }); check(voice.preferences.model === "other/nested/model" && voice.preferences.language === "bg", "saved preferences"); check(voice.preferences.languages.length === 17, "languages"); check(!/PRIVATE_SENTINEL|"key"|extra|terminal/.test(JSON.stringify(voice.preferences)), "no private config");'],
  [50, 'voice.setPreference("key", "f8"); voice.setPreference("language", "xx"); voice.setPreference("language", "bg"); check(!voice.saving && !voice.active && voice.micMuted && !voice._ready && !voice._processActive, "read-only browsing"); voice.hideSettings(root); check(!voice.preferences, "discard browse data on close");'],
  [350, 'check(!voice._processActive && !voice.settingsError, "no delayed fallback");']
], { fastReads: true, fastTimers: true, after: events => assert.deepEqual(events, []) });

offscreen('offscreen voice: newest settings generation wins across reordered replies and owner switches', [
  [50, 'voice.showSettings(root); configReply(0, { language: "en" }); voice.showSettings(otherOwner); check(felan.requests.length === 4, "new read pair"); modelsReply(3); modelsReply(1); check(!voice.preferences, "old reply ignored");'],
  [30, 'configReply(2, { language: "bg" }); configReply(0, { language: "fr" }); check(voice.preferences.language === "bg", "latest generation"); voice.hideSettings(root); check(!!voice.preferences, "old owner cannot close new settings"); voice.hideSettings(otherOwner);'],
  [350, 'check(!voice.preferences && !voice._processActive, "closed");']
], { fastReads: true, fastTimers: true, after: events => assert.deepEqual(events, []) });

for (const action of ['voice.hideSettings(root)', 'felan.connected = false; felan.connected = true', 'voice.daemon = replacement']) {
  offscreen(`offscreen voice: late settings replies cannot survive ${action}`, [
    [50, `voice.showSettings(root); configReply(0, { language: "bg" }); ${action}; modelsReply(1); configReply(0, { language: "fr" });`],
    [350, 'check(!voice.preferences && !voice._processActive && !voice.saving, "late replies discarded without fallback");']
  ], { fastReads: true, fastTimers: true, after: events => assert.deepEqual(events, []) });
}

offscreen('offscreen voice: actual call status supersedes an unfinished fast settings read', [
  [50, 'voice.showSettings(root); configReply(0, { language: "bg" }); voice.startCall();'],
  [200, 'check(voice.inCall && voice.preferences.language === "", "live preferences"); modelsReply(1); check(voice.preferences.language === "", "late browse reply ignored"); voice.showSettings(root); check(felan.requests.length === 2, "live call skips reads"); voice.hideSettings(root); check(voice.inCall && !voice.micMuted, "hiding preserves call");', 'voice.phase === "listening"'],
  [100, 'voice.end();'], [200, 'check(!voice._processActive, "ended");']
], { fastReads: true, scenario: 'settings-delay', after: events => assert.deepEqual(commandTypes(events), ['call.start', 'call.end']) });

for (const failure of ['config error', 'models error', 'invalid config', 'invalid models', 'no model', 'timeout']) {
  offscreen(`offscreen voice: ${failure} falls back once to the existing settings bridge without audio`, [
    [50, 'voice.showSettings(root);'],
    [30, failure === 'config error' ? 'felan.reply(0, null, "rejected");'
      : failure === 'models error' ? 'felan.reply(1, null, "unsupported");'
      : failure === 'invalid config' ? 'configReply(0, { language: "xx" });'
      : failure === 'invalid models' ? 'modelsReply(1, [{ provider: 2 }]);'
      : failure === 'no model' ? 'configReply(0); modelsReply(1, []);' : 'configReply(0);'],
    [100, 'check(!voice.active && voice.micMuted && voice.preferences.language === "", "engine fallback"); configReply(0, { language: "bg" }); modelsReply(1); check(voice.preferences.language === "", "late daemon replies ignored"); voice.hideSettings(root);', '!!voice.preferences'],
    [200, 'check(!voice._processActive && !voice.settingsError, "fallback detached");']
  ], { fastReads: true, fastTimers: true, scenario: 'settings-delay', after: events => {
    assert.equal(events.filter(event => event.event === 'spawn').length, 1);
    assert.deepEqual(commands(events), []);
  } });
}

for (const capability of ['config.get', 'host.voice.models']) {
  offscreen(`offscreen voice: missing ${capability} uses the legacy path without daemon reads`, [
    [50, `felan.operations = felan.operations.filter(function(op) { return op !== "${capability}" }); voice.showSettings(root);`],
    [100, 'check(felan.requests.length === 0 && !voice.active, "legacy browse"); voice.hideSettings(root);', '!!voice.preferences'],
    [200, 'check(!voice._processActive, "detached");']
  ], { fastReads: true, scenario: 'settings-delay', after: events => assert.deepEqual(commands(events), []) });
}

offscreen('offscreen voice: first edit starts the bridge, waits for current choices, sends once and awaits a real ack after hiding', [
  [50, 'voice.showSettings(root); configReply(0); modelsReply(1); voice.setPreference("language", "bg"); voice.setPreference("updates", "after-you-speak"); check(voice.saving && voice._processActive && voice.preferences.language === "", "first edit keeps the overview visible, second ignored"); voice.hideSettings(root);'],
  [10, 'check(voice.saving && !voice._pendingSetting.sent && !voice.preferences, "status without choices cannot send");', 'voice._ready'],
  [10, 'check(voice.saving && voice.preferences.language === "", "sent after choices, no fabricated ack");', 'voice._pendingSetting && voice._pendingSetting.sent'],
  [400, 'check(!voice.saving && !voice._processActive && !voice.settingsError && !voice.active, "confirmed and detached");']
], { fastReads: true, scenario: 'settings-delayed-choices', after: events => {
  assert.deepEqual(commands(events), [{ type: 'settings', settings: { language: 'bg' } }]);
  assert.equal(events.filter(event => event.event === 'spawn').length, 1);
  assert.ok(events.findIndex(event => event.event === 'choices') < events.findIndex(event => event.event === 'command'));
  assert.ok(events.findIndex(event => event.event === 'saved') < events.findIndex(event => event.event === 'closed'));
} });

for (const scenario of ['settings-changed-choices', 'settings-changed-model']) {
  offscreen(`offscreen voice: first edit rejects a stale voice for ${scenario}`, [
    [50, 'voice.showSettings(root); configReply(0); modelsReply(1); voice.setPreference("voice", "ash"); voice.hideSettings(root);'],
    [100, 'check(voice.settingsError.indexOf("no longer available") >= 0, "stale option rejected");', '!voice.saving && !voice._processActive']
  ], { fastReads: true, scenario, after: events => assert.deepEqual(commands(events), []) });
}

for (const scenario of ['settings-error', 'settings-status-error', 'settings-bridge-error', 'settings-exit', 'settings-timeout', 'settings-no-choices']) {
  offscreen(`offscreen voice: ${scenario} resolves a first save after settings are hidden without replay`, [
    [50, 'voice.showSettings(root); configReply(0); modelsReply(1); voice.setPreference("language", "bg"); voice.hideSettings(root);'],
    [700, 'check(!voice.saving && !voice._processActive && voice.settingsError !== "" && !voice.active && voice.micMuted, "failure settled after hide");']
  ], { fastReads: true, scenario, fastTimers: true, after: events => {
    assert.equal(events.filter(event => event.event === 'spawn').length, 1);
    assert.deepEqual(commandTypes(events), scenario === 'settings-no-choices' ? [] : ['settings']);
    if (scenario === 'settings-no-choices') assert.ok(!events.some(event => event.event === 'saved'));
  } });
}

offscreen('offscreen voice: hidden save disconnected before bridge choices cannot send later', [
  [50, 'voice.showSettings(root); configReply(0); modelsReply(1); voice.setPreference("language", "bg"); voice.hideSettings(root);'],
  [100, 'check(voice.saving && !voice._pendingSetting.sent, "waiting for choices"); felan.connected = false;'],
  [400, 'check(!voice.saving && !voice._processActive && voice.settingsError !== "", "disconnected save settled");']
], { fastReads: true, scenario: 'settings-delayed-choices', after: events => assert.deepEqual(commands(events), []) });

for (const scenario of ['settings-delay', 'settings-error', 'settings-status-error']) {
  offscreen(`offscreen voice: ${scenario} on an active call uses only its bridge and never replays microphone commands`, [
    [50, 'voice.startCall();'],
    [150, 'voice.showSettings(root); check(felan.requests.length === 0, "no live daemon settings reads"); voice.setPreference("language", "bg"); voice.hideSettings(root);', 'voice.phase === "listening"'],
    [400, `check(!voice.saving && voice.inCall && !voice.micMuted && ${scenario === 'settings-delay' ? '!voice.settingsError' : 'voice.settingsError !== ""'}, "save outcome preserves call"); voice.end();`],
    [200, 'check(!voice._processActive, "ended");']
  ], { fastReads: true, scenario, after: events => {
    assert.equal(events.filter(event => event.event === 'spawn').length, 1);
    assert.deepEqual(commandTypes(events), ['call.start', 'settings', 'call.end']);
  } });
}

offscreen('offscreen voice: unused, unsupported and lone taps never spawn a bridge', [
  [100, 'check(voice.supported && !voice.active && voice.micMuted, "idle"); voice.down(); voice.down();'],
  [60, 'voice.up();'], [500, 'voice.up(); check(!voice.active, "lone tap"); voice.down();'],
  [50, 'voice.cancel(); voice.up();'],
  [300, 'felan.operations = []; check(!voice.supported, "capability gate"); voice.startCall(); check(voice.error !== "" && !voice.active, "unsupported"); voice.dismiss(); check(voice.error === "", "dismiss");']
], { after: events => assert.deepEqual(events, []) });

offscreen('offscreen voice: a legacy engine without choices cannot start audio from settings', [
  [50, 'voice.showSettings(root);'],
  [500, 'check(voice._ready && !voice.active && !voice.preferences, "old settings"); voice.hideSettings(root);', 'voice.settingsError !== ""'],
  [200, 'check(!voice._processActive && !voice.error, "detached");']
], { fastTimers: true, after: events => assert.deepEqual(commands(events), []) });

offscreen('offscreen voice: closing settings waits for confirmation even with intervening status frames', [
  [50, 'voice.showSettings(root);'],
  [100, 'voice.setPreference("language", "bg"); voice.hideSettings(root);', '!!voice.preferences'],
  [100, 'check(voice.saving && !voice.active && voice.preferences.language === "", "still pending");'],
  [400, 'check(!voice.saving && !voice._processActive && !voice.settingsError, "saved and detached");']
], { scenario: 'settings-delay', after: events => {
  assert.deepEqual(commands(events), [{ type: 'settings', settings: { language: 'bg' } }]);
  assert.ok(events.some(event => event.event === 'saved'));
} });

offscreen('offscreen voice: save timeout and hangup in settings keep controls available without a second bridge', [
  [50, 'voice.startCall();'],
  [100, 'voice.showSettings(root); voice.setPreference("language", "bg");', 'voice.phase === "listening"'],
  [500, 'check(!voice.saving && voice.settingsError && voice.inCall, "save failed but still on call"); voice.end();'],
  [200, 'check(!voice.active && voice.preferences && voice.micMuted, "hung up without losing choices"); voice.hideSettings(root);'],
  [250, 'check(!voice._processActive, "clean exit");']
], { scenario: 'settings-timeout', fastTimers: true, after: events => {
  assert.deepEqual(commandTypes(events), ['call.start', 'settings', 'call.end']);
  assert.equal(events.filter(event => event.event === 'spawn').length, 1);
} });

offscreen('offscreen voice: PTT hold/release stays visible for captions, then drops the idle bridge', [
  [50, 'voice.down();'], [180, 'check(voice.held && !voice.active, "hold threshold");'],
  [300, 'check(voice.active && voice.phase === "listening" && !voice.inCall && !voice.micMuted, "PTT opened"); voice.up();', 'voice.phase === "listening"'],
  [100, 'check(voice.active && !voice.held && voice.micMuted && voice.captions.length === 2, "warm captions");'],
  [1000, 'check(!voice.active && voice.phase === "off" && !voice._processActive, "no idle process");']
], { after: events => assert.deepEqual(commandTypes(events), ['down', 'up']) });

offscreen('offscreen voice: cold release cancels queued microphone intent before bridge readiness', [
  [50, 'voice.down();'], [330, 'check(voice.active && voice.phase === "connecting", "cold connecting"); voice.up();'],
  [1200, 'check(!voice.active && !voice._processActive && voice.micMuted, "cold aborted");']
], { scenario: 'cold', after: events => { assert.equal(events.filter(e => e.event === 'spawn').length, 1); assert.deepEqual(commands(events), []); } });

offscreen('offscreen voice: release during peer connection sends up and ends to prevent a late microphone', [
  [50, 'voice.down();'], [450, 'check(voice.phase === "connecting", "peer connecting"); voice.up();', 'voice._status.phase === "connecting"'],
  [350, 'check(!voice.active && !voice._processActive && voice.micMuted, "peer aborted");']
], { scenario: 'peer-slow', after: events => assert.deepEqual(commandTypes(events), ['down', 'up', 'call.end']) });

offscreen('offscreen voice: double taps explicitly start/end calls without forwarding any taps', [
  [50, 'voice.down();'], [40, 'voice.up();'], [100, 'voice.down();'], [40, 'voice.up(); check(voice.inCall, "call intent"); voice.up();'],
  [200, 'check(voice.inCall && !voice.micMuted, "call started"); voice.down();', 'voice.phase === "listening"'],
  [40, 'voice.up();'], [100, 'voice.down();'], [40, 'voice.up();'],
  [300, 'check(!voice.inCall && !voice.active && voice.micMuted, "call ended");']
], { after: events => assert.deepEqual(commandTypes(events), ['call.start', 'call.end']) });

offscreen('offscreen voice: fast repeated PTT releases cannot become engine double taps', [
  [50, 'voice.down();'], [320, 'voice.up();', '!voice.micMuted'], [15, 'voice.down();'], [270, 'voice.up();'],
  [200, 'check(!voice.inCall && voice.micMuted, "no accidental call"); voice.down();'],
  [320, 'voice.up();', '!voice.micMuted'], [100, 'voice.end();'], [300, 'check(!voice.active && voice.micMuted, "ended");']
], { after: events => {
  const downs = events.filter(event => event.command?.action === 'down');
  assert.equal(downs.length, 2);
  assert.ok(downs[1].at - downs[0].at > 400);
  assert.deepEqual(commandTypes(events), ['down', 'up', 'down', 'up', 'call.end']);
} });

offscreen('offscreen voice: cancel releases a held microphone and ends, including cold call abort', [
  [50, 'voice.down();'], [450, 'check(!voice.micMuted, "held mic"); voice.cancel(); voice.up();', 'voice.phase === "listening"'],
  [300, 'check(!voice.active && voice.micMuted && !voice.held, "cancelled"); voice.startCall(); voice.cancel();'],
  [300, 'check(!voice.active && !voice._processActive && voice.micMuted, "cold call cancelled");']
], { after: events => assert.deepEqual(commandTypes(events), ['down', 'up', 'call.end']) });

offscreen('offscreen voice: start focuses one waiting session before calling and uses engine title', [
  [50, 'voice.startCall();'], [300, 'check(voice.inCall && voice.focus === "two" && voice.title === "Second", "waiting focus"); voice.end();'],
  [300, 'check(!voice._processActive, "ended");']
], { rows: [{ session: 'two', state: 'waiting' }], after: events => {
  assert.deepEqual(commands(events), [{ type: 'focus', session: 'two' }, { type: 'call.start' }, { type: 'call.end' }]);
} });

offscreen('offscreen voice: ambiguous waiting sessions preserve engine focus', [
  [50, 'voice.startCall();'], [300, 'check(voice.focus === "one" && voice.title === "First", "engine focus"); voice.end();'], [300, '']
], { rows: [{ session: 'one', state: 'waiting' }, { session: 'two', state: 'waiting' }], after: events => {
  assert.deepEqual(commandTypes(events), ['call.start', 'call.end']);
} });

offscreen('offscreen voice: bridge errors are inactive, retry starts a new explicit call, dismiss clears error', [
  [50, 'voice.startCall();'], [300, 'check(!voice.active && voice.error === "Stub connection failed", "error"); voice.retry();'],
  [300, 'check(voice.inCall && voice.error === "", "retry"); voice.end();'],
  [300, 'voice.dismiss(); check(!voice.active && voice.error === "", "dismissed");']
], { scenario: 'error-once', after: events => {
  assert.equal(events.filter(event => event.event === 'spawn').length, 2);
  assert.deepEqual(commandTypes(events), ['call.start', 'call.end']);
} });

for (const rows of [[], [{ session: 'two', state: 'waiting' }]]) {
  offscreen(`offscreen voice: retry reaches the engine despite its retained initial off/error status${rows.length ? ' with waiting-session focus' : ''}`, [
    [50, 'voice.startCall();'],
    [350, 'check(!voice.active && !voice._processActive && voice.error === "Stub peer failed", "first start failed"); voice.retry();'],
    [350, 'check(voice.inCall && voice.phase === "listening" && !voice.micMuted && voice.error === "", "retry passed stale error"); voice.end();'],
    [300, 'check(!voice._processActive && voice.micMuted, "retry ended");']
  ], { scenario: 'retry-stale-error', rows, after: events => {
    assert.equal(events.filter(event => event.event === 'spawn').length, 2);
    const attempt = [...(rows.length ? ['focus'] : []), 'call.start', 'call.end'];
    assert.deepEqual(commandTypes(events), [...attempt, ...attempt]);
  } });
}

offscreen('offscreen voice: a fresh PTT hold also passes a retained initial off/error status', [
  [50, 'voice.down();'],
  [450, 'check(voice.active && !voice.micMuted && voice.error === "", "hold passed stale error"); voice.up();', 'voice.phase === "listening"'],
  [100, 'check(voice.micMuted && !voice.inCall, "released"); voice.end();'],
  [300, 'check(!voice._processActive, "ended");']
], { scenario: 'stale-error', after: events => assert.deepEqual(commandTypes(events), ['down', 'up', 'call.end']) });

offscreen('offscreen voice: off/error after dispatch is a new failure, not a stale initial error', [
  [50, 'voice.startCall();'],
  [350, 'check(!voice.active && !voice._processActive && voice.error === "Stub peer failed", "new off error surfaced");']
], { scenario: 'off-error', after: events => assert.deepEqual(commandTypes(events), ['call.start', 'call.end']) });

offscreen('offscreen voice: a non-off initial error still aborts without sending call.start', [
  [50, 'voice.startCall();'],
  [350, 'check(!voice.active && !voice._processActive && voice.error === "Stub peer failed", "initial live error surfaced");']
], { scenario: 'initial-live-error', after: events => assert.deepEqual(commandTypes(events), ['call.end']) });

offscreen('offscreen voice: a changed focus error is not hidden by the retained startup error', [
  [50, 'voice.startCall();'],
  [350, 'check(!voice.active && !voice._processActive && voice.error === "Stub focus failed", "new focus error surfaced");']
], { scenario: 'focus-error', rows: [{ session: 'two', state: 'waiting' }], after: events => {
  assert.deepEqual(commandTypes(events), ['focus', 'call.end']);
} });

offscreen('offscreen voice: release while awaiting focus cannot send a late microphone down', [
  [50, 'voice.down();'],
  [450, 'check(voice.active && voice.phase === "connecting" && voice.micMuted, "awaiting focus"); voice.up();', 'voice._focusPending === "two"'],
  [350, 'check(!voice.active && !voice._processActive && voice.micMuted, "focus wait aborted");']
], { scenario: 'focus-pending', rows: [{ session: 'two', state: 'waiting' }], after: events => {
  assert.deepEqual(commandTypes(events), ['focus', 'call.end']);
} });

for (const scenario of ['focus-pending', 'focus-pending-live']) {
  offscreen(`offscreen voice: ${scenario} times out without guessing or repeatedly focusing`, [
    [50, 'voice.startCall();'],
    [300, 'check(voice.phase === "connecting", "focus still pending");'],
    [800, 'check(!voice.active && !voice._processActive && voice.error.indexOf("timed out") >= 0, "focus timeout");']
  ], { scenario, rows: [{ session: 'two', state: 'waiting' }], fastTimers: true, after: events => {
    assert.deepEqual(commandTypes(events), ['focus', 'call.end']);
  } });
}

for (const scenario of ['malformed', 'status-error', 'exit']) {
  offscreen(`offscreen voice: ${scenario} stops safely without automatic retry`, [
    [50, 'voice.startCall();'], [500, 'check(!voice.active && voice.error !== "", "failure surfaced");'],
    [300, 'check(!voice._processActive && voice.micMuted, "failure cleaned"); voice.dismiss();']
  ], { scenario, after: events => assert.equal(events.filter(event => event.event === 'spawn').length, 1) });
}

offscreen('offscreen voice: daemon disconnect ends a call rather than retaining a hot microphone', [
  [50, 'voice.startCall();'], [300, 'check(!voice.micMuted, "call mic"); felan.connected = false;'],
  [300, 'check(!voice.active && voice.micMuted && voice.error !== "", "disconnected");']
], { after: events => assert.deepEqual(commandTypes(events), ['call.start', 'call.end']) });

offscreen('offscreen voice: losing daemon support during the hold threshold cancels the gesture', [
  [50, 'voice.down();'], [100, 'felan.connected = false;'],
  [400, 'check(!voice.active && !voice.held && !voice._processActive, "no late start");']
], { after: events => assert.deepEqual(events, []) });

offscreen('offscreen voice: a remote hangup after joining a shared call cannot start the microphone again', [
  [50, 'voice.startCall();'],
  [100, 'check(voice.inCall, "joined");', 'voice.phase === "listening"'],
  [550, 'check(!voice.active && voice.micMuted && !voice._processActive, "remote hangup respected");']
], { scenario: 'shared-call-ended', after: events => assert.deepEqual(commands(events), []) });

for (const explicit of [true, false]) {
  offscreen(`offscreen voice: an existing call is not refocused and ends only on explicit hangup (${explicit})`, [
    [50, 'voice.startCall();'],
    [750, `check(voice.inCall && voice.phase === "listening" && voice.focus === "one", "shared call"); ${explicit ? 'voice.end()' : 'felan.connected = false'}`],
    [300, 'check(!voice.active && !voice._processActive, "detached");']
  ], { scenario: 'shared-call', fastTimers: true, rows: [{ session: 'two', state: 'waiting' }],
    after: events => assert.deepEqual(commandTypes(events), explicit ? ['call.end'] : []) });
}

for (const scenario of ['ready-timeout', 'connect-timeout']) {
  offscreen(`offscreen voice: ${scenario} aborts and allows retry`, [
    [50, 'voice.startCall();'], [1100, 'check(!voice.active && voice.error.indexOf("timed out") >= 0, "timeout");'],
    [200, 'check(!voice._processActive && voice.micMuted, "timeout stopped"); voice.retry();'],
    [100, 'check(voice.active && voice.error === "", "retry accepted"); voice.cancel();'],
    [300, 'check(!voice._processActive, "retry cancelled");']
  ], { scenario, fastTimers: true, after: events => assert.equal(events.filter(event => event.event === 'spawn').length, 2) });
}

offscreen('offscreen voice: a lost bridge preserves its last microphone report instead of claiming mute', [
  [50, 'voice.startCall();'],
  [400, 'check(!voice.active && voice.error !== "" && !voice.micMuted, "last known mic state");']
], { scenario: 'exit-hot', after: events => assert.deepEqual(commandTypes(events), ['call.start']) });

offscreen('offscreen voice: lost release times out, sends up and ends the call', [
  [50, 'voice.down();'], [1100, 'check(!voice.active && !voice.held && voice.micMuted && voice.error.indexOf("hold timed out") >= 0, "lost release");']
], { fastTimers: true, after: events => assert.deepEqual(commandTypes(events), ['down', 'up', 'call.end']) });

offscreen('offscreen voice: missing mute acknowledgement aborts with explicit call.end', [
  [50, 'voice.down();'], [450, 'voice.up();', '!voice.micMuted'], [700, 'check(!voice.active && voice.micMuted && voice.error.indexOf("release") >= 0, "mute timeout");']
], { scenario: 'mute-timeout', fastTimers: true, after: events => assert.deepEqual(commandTypes(events), ['down', 'up', 'call.end']) });

offscreen('offscreen voice: controller destruction releases input and a new instance stays idle', [
  [50, 'voice.down();'], [450, 'check(!voice.micMuted, "before destruction"); voice.destroy(); voice = null;', 'voice.phase === "listening"'],
  [300, 'voice = controller.createObject(root); check(!voice.active && voice.micMuted, "new instance idle");'], [300, '']
], { after: events => {
  assert.equal(events.filter(event => event.event === 'spawn').length, 1);
  assert.ok(events.some(event => event.event === 'closed' && event.micMuted), JSON.stringify(events));
  assert.deepEqual(commandTypes(events), ['down', 'up', 'call.end']);
} });

offscreen('offscreen voice: shell reload must end an owned call without replaying microphone intent', [
  [100, 'voice.startCall();'],
  [350, 'check(!voice.micMuted, "before reload"); memory.reloaded = true; Quickshell.reload(false);']
], { reloadSteps: [
  [100, 'check(!voice.active && !voice._processActive, "new generation idle");'], [300, '']
], after: events => {
  assert.equal(events.filter(event => event.event === 'spawn').length, 1);
  assert.ok(events.some(event => event.event === 'closed' && event.micMuted), JSON.stringify(events));
  assert.deepEqual(commandTypes(events), ['call.start', 'call.end']);
} });
