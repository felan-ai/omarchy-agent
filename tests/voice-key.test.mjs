// Every subprocess uses an isolated HOME, a private copied helper and fake desktop CLIs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { copyFileSync, existsSync, lstatSync, mkdirSync, mkdtempSync,
  readFileSync, readdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const source = fileURLToPath(new URL('../plugin/voice-key.mjs', import.meta.url));
const BEGIN = '-- >>> felan-omarchy voice-key >>>';
const END = '-- <<< felan-omarchy voice-key <<<';
const rightOption = `-- Replace only the dictation hold pair; leave Alt + Space alone.
-- Match Omarchy's dictation.lua safeguards for changing modifier masks and AltGr.
do
  local hold = { ignore_mods = true }
  local keys = { "ALT + Alt_R" }
  if require("default.hypr.keyboard").altgr() then
    hold.long_press, hold.non_consuming = true, true
    table.insert(keys, "ISO_Level3_Shift")
  end
  for _, key in ipairs(keys) do
    hl.unbind(key)
    o.bind_hold(key, "Start Felan Voice", "omarchy-shell felan.bar voiceDown", "Release Felan Voice", "omarchy-shell felan.bar voiceUp", hold)
  end
end`;
const choices = ['off', 'right-option', 'Ctrl+Alt+V', 'Ctrl+Shift+Space', 'Super+Shift+V',
  ...Array.from({ length: 12 }, (_, i) => `F${i + 1}`)];
const properties = value => {
  if (value === 'right-option') return ['Alt_R', 8, 108, 'ALT + Alt_R'];
  if (value === 'Ctrl+Alt+V') return ['v', 12, 55, 'CTRL + ALT + V'];
  if (value === 'Ctrl+Shift+Space') return ['space', 5, 65, 'CTRL + SHIFT + SPACE'];
  if (value === 'Super+Shift+V') return ['v', 65, 55, 'SUPER + SHIFT + V'];
  const number = Number(value.slice(1));
  return [value, 0, number < 11 ? 66 + number : 84 + number, value];
};
const binding = (key = 'F8', modmask = 0, extra = {}) => ({
  key, modmask, keycode: 0, release: false, description: 'Personal action',
  dispatcher: 'function: 0x123', submap: '', ...extra,
});
const voice = value => {
  if (value === 'off') return [];
  const [key, modmask] = properties(value);
  return [false, true].map(release => binding(key, modmask, {
    release, description: release ? 'Release Felan Voice' : 'Start Felan Voice',
  }));
};
const stock = () => [false, true].map(release => binding('Alt_R', 8, {
  release, description: release ? 'Stop dictation (push-to-talk)' : 'Start dictation (push-to-talk)',
}));
const block = value => value === 'off' ? '' : `${BEGIN}\n${value === 'right-option' ? rightOption
  : `o.bind_hold("${properties(value)[3]}", "Start Felan Voice", "omarchy-shell felan.bar voiceDown", "Release Felan Voice", "omarchy-shell felan.bar voiceUp")`}\n${END}\n`;

// The fake models only binding writes and compositor inspection/reload. No installed scripts run.
const driver = String.raw`
const fs = require('node:fs');
const path = require('node:path');
const root = process.env.TEST_ROOT;
const scenarioPath = path.join(root, 'scenario.json');
const scenario = JSON.parse(fs.readFileSync(scenarioPath));
const countsPath = path.join(root, 'counts.json');
const counts = fs.existsSync(countsPath) ? JSON.parse(fs.readFileSync(countsPath)) : {};
const bindingsPath = path.join(process.env.HOME, '.config/hypr/bindings.lua');
const statePath = path.join(process.env.XDG_STATE_HOME, 'felan-omarchy/state');
const text = file => fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '';
const save = () => fs.writeFileSync(countsPath, JSON.stringify(counts));
const log = (kind, args) => fs.appendFileSync(path.join(root, 'calls.jsonl'), JSON.stringify({kind, args}) + '\n');
const active = () => {
  const config = text(bindingsPath);
  if (!config.includes(scenario.begin)) return 'off';
  if (config.includes('local keys = { "ALT + Alt_R" }')) return 'right-option';
  return Object.keys(scenario.blocks).find(value => value !== 'off' && config.includes(scenario.blocks[value].trim())) || 'unknown';
};
if (global.fixtureKind === 'hyprctl') {
  const args = process.argv.slice(2);
  log('hyprctl', args);
  if (args.join(' ') === '-j binds') {
    counts.probe = (counts.probe || 0) + 1; save();
    if ((scenario.probeFailAt || []).includes(counts.probe)) { console.error('private compositor socket path'); process.exit(9); }
    if ((scenario.probeMalformedAt || []).includes(counts.probe)) { console.log('not json with private details'); process.exit(0); }
    let binds = counts.reload ? [...scenario.baseBinds] : scenario.initialBinds;
    if (counts.reload) {
      const value = active();
      if (value === 'right-option') binds = binds.filter(bind => !scenario.stockDescriptions.includes(bind.description));
      binds.push(...(scenario.voice[value] || []));
      if (counts.reload === 1 && scenario.afterBinds) binds = scenario.afterBinds;
      if (counts.reload === 2 && scenario.rollbackBinds) binds = scenario.rollbackBinds;
      if (counts.reload === 1 && scenario.omitRelease) binds = binds.filter(bind => bind.description !== 'Release Felan Voice');
      if (counts.reload === 1 && scenario.duplicatePress) binds.push(...binds.filter(bind => bind.description === 'Start Felan Voice'));
      if (counts.reload === 1 && scenario.editAfterProbe) fs.appendFileSync(bindingsPath, '-- concurrent user edit\n');
      binds = binds.map(bind => ({ ...bind, dispatcher: bind.dispatcher.startsWith('function:') ? 'function: 0x' + (100 + counts.reload) : bind.dispatcher }));
    }
    console.log(JSON.stringify(binds));
  } else if (args.join(' ') === '-j configerrors') {
    counts.errors = (counts.errors || 0) + 1; save();
    if ((scenario.errorsFailAt || []).includes(counts.errors)) { console.error('private lua filename'); process.exit(10); }
    console.log(JSON.stringify((scenario.errorsAt || []).includes(counts.errors) ? ['private parse error'] : scenario.cleanErrors));
  } else if (args.join(' ') === 'reload') {
    counts.reload = (counts.reload || 0) + 1; save();
    if ((scenario.reloadFailAt || []).includes(counts.reload)) { console.error('private reload error'); process.exit(11); }
    console.log((scenario.reloadBadOutputAt || []).includes(counts.reload) ? 'private failure' : 'ok');
  } else { console.error('unexpected compositor call'); process.exit(12); }
} else {
  const args = process.argv.slice(2);
  log('writer', args);
  counts.writer = (counts.writer || 0) + 1; save();
  if (scenario.writerFail === 'before') { console.error('private writer diagnostics'); process.exit(13); }
  const [value] = args;
  if (!Object.hasOwn(scenario.blocks, value) || args.length !== 1) process.exit(14);
  const original = text(bindingsPath);
  let outside = original;
  if (original.includes(scenario.begin)) {
    const start = original.indexOf(scenario.begin);
    const end = original.indexOf(scenario.end) + scenario.end.length;
    outside = original.slice(0, start) + original.slice(end + (original[end] === '\n' ? 1 : 0));
    if (end + 1 === original.length && text(statePath).includes('voice_key_added_newline=1\n')) outside = outside.slice(0, -1);
  }
  const added = outside && !outside.endsWith('\n') ? '\n' : '';
  const next = outside + (value === 'off' ? '' : added + scenario.blocks[value]);
  fs.mkdirSync(path.dirname(bindingsPath), {recursive:true});
  if (value === 'off' && !next && text(statePath).includes('voice_key_created=1\n')) {
    if (fs.existsSync(bindingsPath)) fs.unlinkSync(bindingsPath);
  } else if (value !== 'off' || fs.existsSync(bindingsPath)) fs.writeFileSync(bindingsPath, next);
  fs.mkdirSync(path.dirname(statePath), {recursive:true});
  let state = text(statePath).split('\n').filter(line => line && !line.startsWith('voice_key_')).join('\n');
  if (state) state += '\n';
  state += 'voice_key_created=' + (!original && !scenario.existingFile ? 1 : 0) + '\nvoice_key_added_newline=' + (added ? 1 : 0) + '\n';
  if (scenario.editState) state += 'personal=new-user-value\n';
  fs.writeFileSync(statePath, state);
  if (scenario.editDuringWriter) fs.appendFileSync(bindingsPath, '-- concurrent user edit\n');
  if (scenario.editManagedDuringWriter) fs.writeFileSync(bindingsPath, outside + scenario.blocks.F9);
  if (scenario.writerFail === 'after') { console.error('private writer diagnostics'); process.exit(15); }
  console.log('private writer success output');
}
`;

function fixture(t, { value = 'off', binds = [], initialBinds, text = '-- personal binding\n',
  state = 'personal=keep\n', existing = true, ...options } = {}) {
  const root = mkdtempSync(join(tmpdir(), 'voice-key-test-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const home = join(root, 'home');
  const temporary = join(root, 'tmp');
  const bin = join(root, 'bin');
  const checkout = join(root, "checkout ' $(touch PWNED) ; spaces");
  for (const dir of [home, temporary, bin, join(checkout, 'plugin')]) mkdirSync(dir, { recursive: true, mode: 0o700 });
  const helper = join(checkout, 'plugin/voice-key.mjs');
  copyFileSync(source, helper);
  const runtime = join(root, 'driver.cjs');
  writeFileSync(runtime, driver);
  symlinkSync('/bin/bash', join(bin, 'bash'));
  writeFileSync(join(bin, 'hyprctl'), `#!${process.execPath}\nglobal.fixtureKind = 'hyprctl'; require(${JSON.stringify(runtime)});\n`, { mode: 0o700 });
  writeFileSync(join(checkout, 'voice-key.sh'), 'exec "$TEST_NODE" "$TEST_DRIVER" "$@"\n');
  const config = join(home, '.config/hypr/bindings.lua');
  const statePath = join(root, 'state/felan-omarchy/state');
  if (existing) {
    mkdirSync(dirname(config), { recursive: true });
    writeFileSync(config, text + block(value), { mode: 0o640 });
  }
  if (state !== null) {
    mkdirSync(dirname(statePath), { recursive: true });
    writeFileSync(statePath, state, { mode: 0o600 });
  }
  const scenarioPath = join(root, 'scenario.json');
  let scenario = {
    initialBinds: initialBinds ?? [...binds.filter(bind => !(value === 'right-option' && stock().some(stock => stock.description === bind.description))), ...voice(value)],
    baseBinds: binds, blocks: Object.fromEntries(choices.map(value => [value, block(value)])),
    voice: Object.fromEntries(choices.map(value => [value, voice(value)])),
    begin: BEGIN, end: END, stockDescriptions: stock().map(bind => bind.description),
    cleanErrors: [''], existingFile: existing, ...options,
  };
  const update = change => { scenario = { ...scenario, ...change }; writeFileSync(scenarioPath, JSON.stringify(scenario)); };
  update({});
  const env = { HOME: home, XDG_STATE_HOME: join(root, 'state'), TMPDIR: temporary, PATH: bin,
    TEST_NODE: process.execPath, TEST_DRIVER: runtime, TEST_ROOT: root };
  const calls = () => existsSync(join(root, 'calls.jsonl'))
    ? readFileSync(join(root, 'calls.jsonl'), 'utf8').trim().split('\n').map(line => JSON.parse(line)) : [];
  const run = (args, extraEnv = {}) => {
    const result = spawnSync(process.execPath, [helper, ...args], { cwd: root, env: { ...env, ...extraEnv }, encoding: 'utf8', timeout: 20000 });
    assert.equal(result.error, undefined);
    assert.equal(result.signal, null);
    assert.equal(result.stderr, '', 'no sensitive diagnostics');
    assert.equal(result.stdout.split('\n').length, 2, 'exactly one JSON line');
    const response = JSON.parse(result.stdout);
    assert.equal(result.status, response.ok ? 0 : 1);
    return response;
  };
  const backups = () => readdirSync(temporary).filter(name => name.startsWith('felan-voice-key-backup-'));
  return { root, home, temporary, config, statePath, env, run, calls, backups, update,
    writerCalls: () => calls().filter(call => call.kind === 'writer'),
    readConfig: () => existsSync(config) ? readFileSync(config, 'utf8') : null,
    readState: () => existsSync(statePath) ? readFileSync(statePath, 'utf8') : null };
}

test('list exposes only the fixed canonical choices and exact stock conflicts', t => {
  const f = fixture(t, { binds: [...stock(), binding('v', 12), binding('f12')] });
  assert.deepEqual(f.run(['list']), { ok: true, choices: choices.map(value => ({ value,
    ...({ 'right-option': 'dictation', 'Ctrl+Alt+V': 'busy', F12: 'busy' }[value]
      ? { conflict: { 'right-option': 'dictation', 'Ctrl+Alt+V': 'busy', F12: 'busy' }[value] } : {}),
  })) });
  assert.equal(f.writerCalls().length, 0);
  assert.equal(f.calls().some(call => call.args[0] === 'reload'), false);
});

test('every allowlisted non-off id applies via the real relative checkout path, with no interpolation', async t => {
  for (const value of choices.filter(value => value !== 'off')) await t.test(value, t => {
    const f = fixture(t, { text: '-- no final newline' });
    assert.deepEqual(f.run(['apply', value]), { ok: true, value });
    assert.deepEqual(f.writerCalls(), [{ kind: 'writer', args: [value] }]);
    assert.equal(f.readConfig(), '-- no final newline\n' + block(value));
    assert.deepEqual(f.backups(), []);
    assert.equal(existsSync(join(f.root, 'PWNED')), false);
  });
});

test('invalid actions, ids, confirmation tokens and extra arguments never execute anything', t => {
  const f = fixture(t);
  for (const args of [[], ['list', 'extra'], ['apply'], ['apply', 'f8'], ['apply', 'F13'],
    ['apply', 'F8; touch PWNED'], ['apply', '$(touch PWNED)'], ['apply', '../off'],
    ['apply', 'F8\n'], ['apply', 'F8', 'replace-dictation'],
    ['apply', 'off', 'replace-dictation'], ['apply', 'right-option', 'yes'],
    ['apply', 'right-option', 'replace-dictation', 'extra']]) {
    assert.deepEqual(f.run(args), { ok: false, error: 'failed' }, JSON.stringify(args));
  }
  assert.deepEqual(f.calls(), []);
});

test('stock Right Option requires explicit consent, rechecks and leaves Alt+Space alone', t => {
  const altSpace = binding('space', 8, { description: 'Toggle dictation' });
  const f = fixture(t, { binds: [...stock(), altSpace] });
  assert.deepEqual(f.run(['apply', 'right-option']), { ok: false, error: 'dictation' });
  assert.equal(f.writerCalls().length, 0);
  assert.deepEqual(f.run(['apply', 'right-option', 'replace-dictation']), { ok: true, value: 'right-option' });
  assert.equal(f.writerCalls().length, 1);
});

test('personal Right Alt, AltGr, partial or duplicate stock and other-submap mappings are never replaced', async t => {
  const cases = [
    [binding('Alt_R', 8)], [binding('Alt_R', 0)], [binding('ALT_R', 65)],
    [binding('ISO_Level3_Shift', 0)], [...stock(), binding('ISO_LEVEL3_SHIFT', 0)],
    [stock()[0]], [...stock(), stock()[0]], [...stock(), binding('Alt_R', 8)],
    stock().map(bind => ({ ...bind, submap: 'personal' })),
    [binding('', 8, { keycode: 108 })],
  ];
  for (const [index, binds] of cases.entries()) await t.test(String(index), t => {
    const f = fixture(t, { binds });
    assert.equal(f.run(['list']).choices.find(choice => choice.value === 'right-option').conflict, 'busy');
    assert.deepEqual(f.run(['apply', 'right-option', 'replace-dictation']), { ok: false, error: 'busy' });
    assert.equal(f.writerCalls().length, 0);
  });
});

test('named keys are case-insensitive and modifiers remain significant', t => {
  const f = fixture(t, { binds: [...stock().map(bind => ({ ...bind, key: 'ALT_R' })),
    binding('V', 12), binding('SPACE', 5), binding('f1'), binding('v', 64), binding('F8', 1)] });
  const result = f.run(['list']);
  const conflict = id => result.choices.find(choice => choice.value === id).conflict;
  assert.equal(conflict('right-option'), 'dictation');
  for (const value of ['Ctrl+Alt+V', 'Ctrl+Shift+Space', 'F1']) assert.equal(conflict(value), 'busy');
  for (const value of ['Super+Shift+V', 'F8']) assert.equal(conflict(value), undefined);
});

test('all explicit keycode-only conflicts use XKB evdev codes, including noncontiguous F11/F12', async t => {
  for (const value of choices.filter(value => value !== 'off')) await t.test(value, t => {
    const [, mask, keycode] = properties(value);
    const f = fixture(t, { binds: [binding('', mask, { keycode })] });
    assert.equal(f.run(['list']).choices.find(choice => choice.value === value).conflict, 'busy');
    assert.deepEqual(f.run(['apply', value]), { ok: false, error: 'busy' });
    assert.equal(f.writerCalls().length, 0);
  });
});

test('ignore-mods and catch-all mappings block an otherwise free chord', t => {
  const f = fixture(t, { binds: [binding('V', 0, { ignore_mods: true }), binding('', 5, { catch_all: true })] });
  const result = f.run(['list']);
  for (const value of ['Ctrl+Alt+V', 'Ctrl+Shift+Space', 'Super+Shift+V'])
    assert.equal(result.choices.find(choice => choice.value === value).conflict, 'busy');
});

test('a modal catch-all does not reserve the global function keys or Right Option', t => {
  const modal = binding('', 0, { catch_all: true, submap: 'mac-mission-control', submap_universal: 'false' });
  const f = fixture(t, { binds: [...stock(), modal] });
  const { choices } = f.run(['list']);
  assert.equal(choices.find(row => row.value === 'right-option').conflict, 'dictation');
  assert.ok(choices.filter(row => row.value.startsWith('F')).every(row => !row.conflict));
  assert.deepEqual(f.run(['apply', 'F8']), { ok: true, value: 'F8' });
  const universal = fixture(t, { binds: [{ ...modal, submap_universal: 'true' }] });
  assert.deepEqual(universal.run(['apply', 'F8']), { ok: false, error: 'busy' });
});

test('apply rechecks a collision that appeared since list', t => {
  const f = fixture(t);
  assert.equal(f.run(['list']).choices.find(choice => choice.value === 'F8').conflict, undefined);
  f.update({ initialBinds: [binding('f8')] });
  assert.deepEqual(f.run(['apply', 'F8']), { ok: false, error: 'busy' });
  assert.equal(f.writerCalls().length, 0);
});

test('an existing apply lock is busy and is never removed by another invocation', t => {
  const f = fixture(t);
  const hash = createHash('sha256').update([f.config, f.statePath].join('\0')).digest('hex').slice(0, 24);
  const lock = join(f.temporary, `felan-voice-key-${process.getuid()}-${hash}.lock`);
  mkdirSync(lock, { mode: 0o700 });
  assert.deepEqual(f.run(['apply', 'F8']), { ok: false, error: 'busy' });
  assert.equal(existsSync(lock), true);
  assert.equal(f.writerCalls().length, 0);
});

test('switching and off remove only the owned pair and restore stock dictation', t => {
  const personal = binding('F3');
  const f = fixture(t, { value: 'right-option', binds: [...stock(), personal] });
  assert.equal(f.run(['list']).choices.find(choice => choice.value === 'right-option').conflict, undefined);
  assert.deepEqual(f.run(['apply', 'F8']), { ok: true, value: 'F8' });
  assert.equal(f.readConfig(), '-- personal binding\n' + block('F8'));
  assert.deepEqual(f.run(['apply', 'Ctrl+Alt+V']), { ok: true, value: 'Ctrl+Alt+V' });
  assert.deepEqual(f.run(['apply', 'off']), { ok: true, value: 'off' });
  assert.equal(f.readConfig(), '-- personal binding\n');
  assert.deepEqual(f.writerCalls().map(call => call.args), [['F8'], ['Ctrl+Alt+V'], ['off']]);
});

test('same-key apply and off are idempotent and do not claim unowned voice descriptions', t => {
  const f = fixture(t, { value: 'F8' });
  assert.deepEqual(f.run(['apply', 'F8']), { ok: true, value: 'F8' });
  assert.equal(f.writerCalls().length, 0);
  assert.deepEqual(f.run(['apply', 'off']), { ok: true, value: 'off' });
  assert.deepEqual(f.run(['apply', 'off']), { ok: true, value: 'off' });
  assert.equal(f.writerCalls().length, 1);
  const g = fixture(t, { binds: voice('F8') });
  assert.deepEqual(g.run(['apply', 'F8']), { ok: false, error: 'busy' });
  assert.equal(g.writerCalls().length, 0);
});

test('probe, configerrors and malformed data fail closed before any writer call', async t => {
  for (const options of [{ probeFailAt: [1] }, { probeMalformedAt: [1] },
    { initialBinds: {} }, { initialBinds: [binding('F8', '0')] },
    { initialBinds: [binding('', 0, { keycode: -1 })] }, { errorsFailAt: [1] },
    { errorsAt: [1] }, { cleanErrors: 'private error' }]) {
    await t.test(JSON.stringify(options), t => {
      const f = fixture(t, options);
      const config = f.readConfig();
      assert.deepEqual(f.run(['apply', 'F8']), { ok: false, error: 'unavailable' });
      assert.equal(f.readConfig(), config);
      assert.equal(f.writerCalls().length, 0);
      assert.deepEqual(f.backups(), []);
    });
  }
});

test('both JSON no-error shapes, [] and [""], are accepted', t => {
  for (const cleanErrors of [[], [''], ['', '  ']]) {
    const f = fixture(t, { cleanErrors });
    assert.deepEqual(f.run(['apply', 'F8']), { ok: true, value: 'F8' });
  }
});

test('writer, reload, configerrors and pair verification failures restore exact files and modes', async t => {
  for (const options of [{ writerFail: 'before' }, { writerFail: 'after' }, { reloadFailAt: [1] },
    { reloadBadOutputAt: [1] }, { errorsAt: [2] }, { errorsFailAt: [2] },
    { probeFailAt: [2] }, { probeMalformedAt: [2] }, { omitRelease: true }, { duplicatePress: true },
    { afterBinds: [...voice('F8'), binding('F8')] },
    { afterBinds: voice('F9') }, { afterBinds: voice('F8').map(bind => ({ ...bind, modmask: 1 })) }]) {
    await t.test(JSON.stringify(options), t => {
      const f = fixture(t, { value: 'F4', text: '-- personal π\n', ...options });
      const config = f.readConfig();
      const state = f.readState();
      assert.deepEqual(f.run(['apply', 'F8']), { ok: false, error: 'failed' });
      assert.equal(f.readConfig(), config);
      assert.equal(f.readState(), state);
      assert.equal(lstatSync(f.config).mode & 0o777, 0o640);
      assert.equal(lstatSync(f.statePath).mode & 0o777, 0o600);
      assert.deepEqual(f.backups(), []);
    });
  }
});

test('verification detects disappearing foreign bindings despite unstable Lua function pointers', t => {
  const f = fixture(t, { binds: [binding('F3')], afterBinds: voice('F8') });
  assert.deepEqual(f.run(['apply', 'F8']), { ok: false, error: 'failed' });
  assert.equal(f.readConfig(), '-- personal binding\n');
  const g = fixture(t, { binds: [binding('F3')] });
  assert.deepEqual(g.run(['apply', 'F8']), { ok: true, value: 'F8' });
});

test('verification allows renumbered Lua callbacks but not changed dispatcher arguments', t => {
  const lua = binding('F3', 0, { arg: '53' });
  const f = fixture(t, { binds: [lua], afterBinds: [{ ...lua, arg: '57' }, ...voice('F8')] });
  assert.deepEqual(f.run(['apply', 'F8']), { ok: true, value: 'F8' });
  const workspace = binding('F3', 0, { dispatcher: 'workspace', arg: '1' });
  const g = fixture(t, { binds: [workspace], afterBinds: [{ ...workspace, arg: '2' }, ...voice('F8')] });
  assert.deepEqual(g.run(['apply', 'F8']), { ok: false, error: 'failed' });
});

test('panel-only restores dictation when Hyprland renumbers Lua dispatchers, but still verifies their names', t => {
  const action = binding('PRINT', 0, { dispatcher: 'HL.Dispatcher(exec_cmd)', arg: '469' });
  const make = replacement => fixture(t, { value: 'right-option', binds: [...stock(), action],
    afterBinds: [...stock(), { ...action, ...replacement }] });
  const f = make({ arg: '473' });
  assert.deepEqual(f.run(['apply', 'off']), { ok: true, value: 'off' });
  assert.equal(f.readConfig(), '-- personal binding\n');
  const g = make({ dispatcher: 'HL.Dispatcher(global)', arg: '473' });
  assert.deepEqual(g.run(['apply', 'off']), { ok: false, error: 'failed' });
  assert.equal(g.readConfig(), '-- personal binding\n' + block('right-option'));
});

test('verification accepts explicit keycode-only resulting press and release pairs', t => {
  const f = fixture(t, { afterBinds: voice('F8').map(bind => ({ ...bind, key: '', keycode: 74 })) });
  assert.deepEqual(f.run(['apply', 'F8']), { ok: true, value: 'F8' });
});

test('off verifies absence and rolls back if any Felan Voice pair remains', t => {
  const f = fixture(t, { value: 'F8', afterBinds: voice('F8') });
  const config = f.readConfig();
  assert.deepEqual(f.run(['apply', 'off']), { ok: false, error: 'failed' });
  assert.equal(f.readConfig(), config);
});

test('failed apply restores absence of files it created', t => {
  const f = fixture(t, { existing: false, state: null, omitRelease: true });
  assert.deepEqual(f.run(['apply', 'F8']), { ok: false, error: 'failed' });
  assert.equal(f.readConfig(), null);
  assert.equal(f.readState(), null);
});

test('rollback failure retains a private backup and returns only the rollback code', t => {
  const f = fixture(t, { reloadFailAt: [1, 2] });
  assert.deepEqual(f.run(['apply', 'F8']), { ok: false, error: 'rollback' });
  const [backup] = f.backups();
  assert.ok(backup);
  const path = join(f.temporary, backup);
  assert.equal(lstatSync(path).mode & 0o777, 0o700);
  for (const name of readdirSync(path)) assert.equal(lstatSync(join(path, name)).mode & 0o777, 0o600);
  assert.equal(readFileSync(join(path, 'bindings.lua'), 'utf8'), '-- personal binding\n');
  const g = fixture(t, { value: 'F4', omitRelease: true, rollbackBinds: [] });
  assert.deepEqual(g.run(['apply', 'F8']), { ok: false, error: 'rollback' });
  assert.equal(g.readConfig(), '-- personal binding\n' + block('F4'));
  assert.equal(g.backups().length, 1);
});

test('concurrent personal edits during writer, during verification or to state are never clobbered', async t => {
  for (const options of [{ editDuringWriter: true }, { editAfterProbe: true }, { editState: true }]) {
    await t.test(JSON.stringify(options), t => {
      const f = fixture(t, options);
      assert.deepEqual(f.run(['apply', 'F8']), { ok: false, error: 'rollback' });
      if (options.editState) assert.match(f.readState(), /personal=new-user-value/);
      else assert.match(f.readConfig(), /-- concurrent user edit\n$/);
      assert.equal(f.backups().length, 1);
    });
  }
  const managed = fixture(t, { editManagedDuringWriter: true });
  assert.deepEqual(managed.run(['apply', 'F8']), { ok: false, error: 'rollback' });
  assert.equal(managed.readConfig(), '-- personal binding\n' + block('F9'));
  const metadata = fixture(t, { state: 'voice_key_personal=keep\n' });
  assert.deepEqual(metadata.run(['apply', 'F8']), { ok: false, error: 'rollback' });
  assert.equal(metadata.backups().length, 1, 'unknown voice_key_ fields are personal, not rollback metadata');
});

test('damaged or edited markers, stale managed config and symlink targets are unavailable', async t => {
  for (const text of [BEGIN + '\n', END + '\n', block('F8') + block('F8'),
    block('F8').replace('voiceDown', 'arbitrary-command'), '-- prefix ' + block('F8')]) {
    await t.test(text.slice(0, 60), t => {
      const f = fixture(t, { text });
      assert.deepEqual(f.run(['apply', 'F8']), { ok: false, error: 'unavailable' });
      assert.equal(f.writerCalls().length, 0);
    });
  }
  const stale = fixture(t, { value: 'F8', initialBinds: [] });
  assert.deepEqual(stale.run(['apply', 'F9']), { ok: false, error: 'unavailable' });
  const f = fixture(t);
  const target = join(f.root, 'personal-target');
  writeFileSync(target, 'preserve me');
  rmSync(f.config);
  symlinkSync(target, f.config);
  assert.deepEqual(f.run(['apply', 'F8']), { ok: false, error: 'unavailable' });
  assert.equal(readFileSync(target, 'utf8'), 'preserve me');
  assert.equal(f.writerCalls().length, 0);
});

test('environment bash startup scripts are never executed', t => {
  const f = fixture(t);
  const script = join(f.root, 'startup.sh');
  const marker = join(f.root, 'unsafe-startup');
  writeFileSync(script, `echo unsafe > '${marker}'\n`);
  assert.deepEqual(f.run(['apply', 'F8'], { BASH_ENV: script, ENV: script }), { ok: true, value: 'F8' });
  assert.equal(existsSync(marker), false);
});
