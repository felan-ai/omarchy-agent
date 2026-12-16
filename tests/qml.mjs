#!/usr/bin/env node
// Real QML + bridge + private NDJSON fixtures; no audio, compositor or installed
// voice engine. --live permits only daemon status/update reads, never Voice.
// node tests/qml.mjs [--shots <dir>] [--theme <omarchy theme>] [--live]
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { cpSync, mkdtempSync, mkdirSync, rmSync, symlinkSync, writeFileSync, chmodSync, copyFileSync, readdirSync, readFileSync, existsSync, renameSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const repo = resolve(fileURLToPath(new URL('..', import.meta.url)));
const shell = process.env.OMARCHY_SHELL ?? '/usr/share/omarchy/shell';
const styleQuery = '-j --batch getoption decoration:rounding ; getoption general:gaps_out ; getoption animations:enabled';
const option = name => {
  const index = process.argv.indexOf(name);
  return index > 0 ? process.argv[index + 1] : '';
};
const shots = option('--shots') ? resolve(option('--shots')) : '';
const theme = option('--theme');
const live = process.argv.includes('--live');
if (shots) mkdirSync(shots, { recursive: true });
if (spawnSync('quickshell', ['--version']).status !== 0) throw new Error('quickshell is not installed');
const liveCli = live ? spawnSync('sh', ['-c', 'command -v felan'], { encoding: 'utf8' }).stdout.trim() : '';
if (live && !liveCli) throw new Error('felan is not installed');

const work = mkdtempSync(join(tmpdir(), 'felan-bar-qml-'));
let failed = 0;
let interrupted = false;
const children = new Set();
const onSignal = () => {
  interrupted = true;
  for (const child of children) child.kill('SIGTERM');
};
process.on('SIGINT', onSignal);
process.on('SIGTERM', onSignal);
function tracked(...args) {
  const child = spawn(...args);
  children.add(child);
  child.once('close', () => children.delete(child));
  return child;
}
const qmlError = /\b(?:ERROR|FATAL)\b|\bWARN\b.*\.(?:qml|js)(?::\d+|\[\d+)|TypeError|ReferenceError|is not defined|Cannot assign|Unable to assign|Binding loop/;
const jsonLines = path => existsSync(path) ? readFileSync(path, 'utf8').trim().split('\n').filter(Boolean).map(JSON.parse) : [];
async function until(condition, name, timeout = 3000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    if (condition()) return;
    await delay(25);
  }
  throw new Error(`Timed out waiting for ${name}`);
}
function alive(pid) {
  try { return !/^\d+ \(.*\) Z /.test(readFileSync(`/proc/${pid}/stat`, 'utf8')); }
  catch (error) { if (error.code !== 'ENOENT') throw error; return false; }
}
async function stopChild(child) {
  if (!child?.pid || !children.has(child)) return;
  child.kill('SIGTERM');
  try { await until(() => child.exitCode !== null || child.signalCode !== null, 'child shutdown'); }
  catch { child.kill('SIGKILL'); await until(() => !children.has(child), 'forced child shutdown'); }
}

try {
  const harness = join(work, 'harness');
  mkdirSync(harness);
  // voice-key.mjs resolves its real writer beside the copied plugin directory.
  copyFileSync(join(repo, 'voice-key.sh'), join(work, 'voice-key.sh'));
  mkdirSync(join(work, 'lib'));
  copyFileSync(join(repo, 'lib/common.sh'), join(work, 'lib/common.sh'));
  for (const name of readdirSync(join(repo, 'plugin'))) {
    // Avoid resolving Panel.qml's qs.Ui base to itself.
    cpSync(join(repo, 'plugin', name), join(harness, name === 'Panel.qml' ? 'BarPanel.qml' : name), { recursive: true });
  }
  for (const name of readdirSync(join(repo, 'tests/qml'))) copyFileSync(join(repo, 'tests/qml', name), join(harness, name));
  symlinkSync(join(shell, 'Commons'), join(harness, 'Commons'));
  cpSync(join(shell, 'Ui'), join(harness, 'Ui'), { recursive: true, verbatimSymlinks: true });
  // Only the compositor-dependent KeyboardPanel is replaced.
  copyFileSync(join(repo, 'tests/qml/KeyboardPanel.qml'), join(harness, 'Ui/KeyboardPanel.qml'));
  const omarchy = join(work, 'omarchy');
  const assets = join(omarchy, 'shell/plugins/agents/assets');
  cpSync(join(shell, 'plugins/agents/assets'), assets, { recursive: true });
  // ProviderLogo probes optional light twins before falling back to the base
  // mark. Supply that identical fallback in the fixture, without hiding QML
  // warnings or changing installed assets (Claude has no twin on this host).
  for (const name of readdirSync(assets).filter(name => name.endsWith('.svg') && !name.endsWith('-light.svg'))) {
    const twin = join(assets, name.replace(/\.svg$/, '-light.svg'));
    if (!existsSync(twin)) copyFileSync(join(assets, name), twin);
  }

  const bin = join(work, 'bin');
  mkdirSync(bin);
  function executable(name, source) {
    writeFileSync(join(bin, name), source, { mode: 0o700 });
  }
  // A closed PATH prevents a missing/broken fixture executable from resolving
  // to the installed CLI, terminal, browser or desktop tools further down PATH.
  for (const name of ['quickshell', 'sh', 'setsid', 'id', 'fc-match',
    'bash', 'awk', 'cat', 'dirname', 'grep', 'head', 'tail', 'wc', 'mktemp', 'mkdir', 'mv', 'rm', 'sed', 'touch']) {
    const found = spawnSync('sh', ['-c', `command -v ${name}`], { encoding: 'utf8' }).stdout.trim();
    if (!found) throw new Error(`${name} is not installed`);
    symlinkSync(found, join(bin, name));
  }
  // The fake compositor reads only the private Lua written by the real bash
  // writer. A one-shot reload failure exercises its actual rollback path.
  const desktopDriver = `#!${process.execPath}
const fs = require('node:fs');
const path = require('node:path');
const root = process.env.FELAN_BAR_FIXTURE;
if (!root || fs.readFileSync(path.join(root, 'fixture'), 'utf8') !== process.env.FELAN_BAR_RUN_ID
  || process.env.HOME !== path.join(root, 'home')) throw new Error('Private fixture required');
const text = file => fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '';
const rows = file => text(file).trim().split('\\n').filter(Boolean).map(JSON.parse);
const bindingsPath = path.join(process.env.HOME, '.config/hypr/bindings.lua');
const statePath = path.join(process.env.XDG_STATE_HOME, 'felan-omarchy/state');
const active = () => {
  const lua = text(bindingsPath);
  if (!lua.includes('-- >>> felan-omarchy voice-key >>>')) return 'off';
  if (lua.includes('o.bind_hold(key,')) return 'right-option';
  const match = /o\\.bind_hold\\("([^"]+)"/.exec(lua);
  return match ? match[1] : 'unknown';
};
const pair = (key, modmask, press, release) => [false, true].map(up => ({ key, modmask,
  release: up, description: up ? release : press, dispatcher: 'exec', submap: '' }));
const stock = pair('Alt_R', 8, 'Start dictation (push-to-talk)', 'Stop dictation (push-to-talk)');
const personal = [
  { key: 'space', modmask: 8, release: false, description: 'Toggle dictation', dispatcher: 'exec', submap: '' },
  { key: 'v', modmask: 12, release: false, description: 'Personal action', dispatcher: 'exec', submap: '' },
];
const binds = () => {
  const key = active();
  const props = { 'right-option': ['Alt_R', 8], 'CTRL + ALT + V': ['v', 12],
    'CTRL + SHIFT + SPACE': ['space', 5], 'SUPER + SHIFT + V': ['v', 65] }[key] || [key, 0];
  return [...personal, ...(key === 'right-option' ? [] : stock),
    ...(key === 'off' ? [] : pair(...props, 'Start Felan Voice', 'Release Felan Voice'))];
};
const kind = path.basename(process.argv[1]);
const args = process.argv.slice(2);
const journal = path.join(root, 'desktop.jsonl');
fs.appendFileSync(journal, JSON.stringify({ kind, args, active: active() }) + '\\n');
if (kind === 'hyprctl') {
  if (args.join(' ') === '-j binds') console.log(JSON.stringify(binds()));
  else if (args.join(' ') === '-j configerrors') console.log('[]');
  else if (args.join(' ') === ${JSON.stringify(styleQuery)}) console.log('[]');
  else if (args.join(' ') === 'reload') {
    const failure = path.join(root, 'fail-next-reload');
    if (fs.existsSync(failure)) { fs.unlinkSync(failure); process.exit(1); }
    console.log('ok');
  } else process.exit(94);
} else {
  if (args.length !== 1 || !['inspect', 'release-settings', 'fail-next-reload'].includes(args[0])) process.exit(95);
  if (args[0] !== 'inspect') fs.writeFileSync(path.join(root, args[0]), 'ready');
  const events = rows(path.join(root, 'voice.jsonl'));
  console.log(JSON.stringify({ ok: true, bindings: text(bindingsPath), state: text(statePath), binds: binds(),
    reloads: rows(journal).filter(row => row.kind === 'hyprctl' && row.args[0] === 'reload').length,
    helpers: rows(path.join(root, 'pids.jsonl')).filter(row => row.role === 'key').length,
    bridges: rows(path.join(root, 'pids.jsonl')).filter(row => row.role === 'bridge').length,
    engines: events.filter(row => row.event === 'launch').length,
    commands: events.filter(row => row.event === 'command').map(row => row.command),
    daemon: rows(path.join(root, 'daemon.jsonl')) }));
}
`;
  executable('hyprctl', desktopDriver);
  executable('fixture', desktopDriver);
  executable('felan', `#!${process.execPath}
const fs = require('node:fs');
const { spawnSync } = require('node:child_process');
const args = process.argv.slice(2);
fs.appendFileSync(process.env.FELAN_BAR_FIXTURE + '/cli.jsonl', JSON.stringify(args) + '\\n');
if (${live}) {
  if (!['daemon status --json', 'update --check --json'].includes(args.join(' '))) process.exit(91);
  const env = { ...process.env, HOME: ${JSON.stringify(process.env.HOME)}, PATH: ${JSON.stringify(process.env.PATH)} };
  for (const [key, value] of Object.entries(${JSON.stringify(Object.fromEntries(['FELAN_AGENT_DIR', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME'].map(key => [key, process.env[key] ?? null])))})) {
    if (value === null) delete env[key]; else env[key] = value;
  }
  const result = spawnSync(${JSON.stringify(liveCli)}, args, { env, stdio: 'inherit' });
  process.exit(result.status ?? 1);
}
if (args.join(' ') === 'daemon status --json') console.log(JSON.stringify({ running: true, endpoint: process.env.FELAN_BAR_SOCKET, clientVersion: '0.44.1', daemonVersion: '0.9.0' }));
else if (args.join(' ') === 'update --check --json') console.log(JSON.stringify({ current: '0.44.1', latest: '0.45.0', updateAvailable: true, command: 'felan update' }));
else if (args.join(' ') === 'voice --background') import(${JSON.stringify(new URL('../tools/fake-voice.mjs', import.meta.url).href)});
else process.exit(92);
`);
  // Record the forked setsid bridge as well as the detached fake engine, so a
  // failed assertion/timeout cannot strand either process outside Quickshell.
  executable('node', `#!/bin/sh\ncase "$1" in */voice-key.mjs) role=key ;; */voice-bridge.mjs) role=bridge ;; *) exit 96 ;; esac\nprintf '{"role":"%s","pid":%s}\\n' "$role" "$$" >> "$FELAN_BAR_FIXTURE/pids.jsonl"\nexec ${JSON.stringify(process.execPath)} "$@"\n`);
  // Daemon.qml's pre-JSON fallback hardcodes /tmp. A broken fake CLI must
  // fail closed inside the fixture, never discover this user's real socket.
  if (!live) executable('realpath', '#!/bin/sh\n[ "$1" = /tmp ] || exit 93\nprintf "%s\\n" "$FELAN_BAR_FIXTURE/tmp"\n');
  for (const name of ['omarchy-launch-tui', 'omarchy-launch-floating-terminal-with-presentation']) {
    executable(name, `#!/bin/sh\nprintf '%s %s\\n' "$PWD" "$*" >> "$FELAN_BAR_LAUNCHES"\n`);
  }
  if (!live) {
    const safety = join(work, 'safety');
    mkdirSync(safety);
    const env = { ...process.env, PATH: bin, FELAN_BAR_FIXTURE: safety };
    const cli = join(bin, 'felan');
    // Probe the legacy resolver with the fake CLI absent and failing. Neither
    // condition may find an installed felan or name its well-known /tmp socket.
    const legacy = 'command -v "$0" >/dev/null || exit 3; out=$("$0" daemon status --json); '
      + 'case $out in *\'"endpoint"\'*) printf "%s\\n" "$out" ;; '
      + '*) printf "%s/felan-%s-daemon-v1/production/ipc.sock\\n" "$(realpath /tmp)" "$(id -u)" ;; esac';
    renameSync(cli, `${cli}.saved`);
    try {
      assert.equal(spawnSync('sh', ['-c', legacy, 'felan'], { env }).status, 3, 'missing fake CLI never resolves to installed felan');
      executable('felan', '#!/bin/sh\nexit 1\n');
      const fallback = spawnSync('sh', ['-c', legacy, 'felan'], { env, encoding: 'utf8' });
      assert.equal(fallback.status, 0);
      assert.equal(fallback.stdout.trim(), join(safety, 'tmp', `felan-${process.getuid()}-daemon-v1/production/ipc.sock`), 'failed fake CLI legacy path remains private');
    } finally { renameSync(`${cli}.saved`, cli); }
    console.log('isolation: missing/failed CLI probes passed');
  }

  for (const scenario of live ? ['live'] : ['running', 'waiting', 'limit', 'old', 'voice-race', 'voice-error', 'voice-settings']) {
    if (interrupted) throw new Error('QML harness interrupted');
    const fixture = join(work, scenario);
    mkdirSync(fixture, { mode: 0o700 });
    const runId = `${work}:${scenario}`;
    writeFileSync(join(fixture, 'fixture'), runId);
    const home = join(fixture, 'home');
    const runtime = join(fixture, 'runtime');
    const agentDir = join(fixture, 'agent');
    const cwd = join(home, 'Work/felan');
    const folders = join(fixture, 'folders');
    for (const directory of [home, runtime, agentDir, cwd, join(fixture, 'tmp')]) mkdirSync(directory, { recursive: true, mode: 0o700 });
    chmodSync(runtime, 0o700);
    for (const name of ['agate', 'Beta', 'gamma/deep', '.hidden']) mkdirSync(join(folders, name), { recursive: true });
    symlinkSync(join(folders, 'gamma'), join(folders, 'link'));
    writeFileSync(join(folders, 'notes.txt'), '');
    // Read the user's theme only; all config reads/writes belong to this home.
    const currentTheme = theme ? join(shell, '../themes', theme) : join(process.env.HOME, '.local/state/omarchy/current/theme');
    mkdirSync(join(home, '.local/state/omarchy/current'), { recursive: true });
    if (existsSync(currentTheme)) symlinkSync(currentTheme, join(home, '.local/state/omarchy/current/theme'));
    mkdirSync(join(home, '.config/hypr'), { recursive: true });
    writeFileSync(join(home, '.config/hypr/bindings.lua'), scenario === 'voice-settings' ? '-- Personal bindings stay byte-for-byte, even without a final newline.' : `-- >>> felan-omarchy voice-key >>>
o.bind_hold(key, "Start Felan Voice", "omarchy-shell felan.bar voiceDown", "Release Felan Voice", "omarchy-shell felan.bar voiceUp", hold)
-- <<< felan-omarchy voice-key <<<\n`);
    if (scenario === 'voice-settings') {
      mkdirSync(join(fixture, 'state/felan-omarchy'), { recursive: true });
      writeFileSync(join(fixture, 'state/felan-omarchy/state'), 'personal=keep\n');
    }
    const launches = join(fixture, 'launches');
    const env = { ...process.env, HOME: home, QT_QPA_PLATFORM: 'offscreen', QT_QUICK_BACKEND: 'software',
      XDG_RUNTIME_DIR: runtime, XDG_CONFIG_HOME: join(home, '.config'), XDG_CACHE_HOME: join(fixture, 'cache'),
      XDG_DATA_HOME: join(fixture, 'data'), XDG_STATE_HOME: join(fixture, 'state'), TMPDIR: join(fixture, 'tmp'),
      PATH: bin, FELAN_AGENT_DIR: agentDir, FELAN_BAR_FIXTURE: fixture, FELAN_BAR_RUN_ID: runId,
      OMARCHY_PATH: omarchy,
      FELAN_BAR_SOCKET: join(agentDir, 'daemon.sock'), FELAN_BAR_SCENARIO: scenario, FELAN_BAR_SHOTS: shots, FELAN_BAR_THEME: theme,
      FELAN_BAR_FOLDERS: folders, FELAN_BAR_LAUNCHES: launches, FELAN_BAR_CWD: cwd };
    for (const name of ['WAYLAND_DISPLAY', 'DISPLAY', 'QT_QPA_PLATFORMTHEME', 'HYPRLAND_INSTANCE_SIGNATURE', 'SWAYSOCK', 'DBUS_SESSION_BUS_ADDRESS', 'PULSE_SERVER']) delete env[name];
    let daemon;
    let qs;
    let output = '';
    const errors = [];
    try {
      if (!live) {
        const probe = spawnSync(join(bin, 'felan'), ['daemon', 'status', '--json'], { env, encoding: 'utf8' });
        assert.equal(probe.status, 0, 'fake CLI must answer before any QML is loaded');
        assert.equal(JSON.parse(probe.stdout).endpoint, env.FELAN_BAR_SOCKET, 'fake CLI names only the private endpoint');
        daemon = tracked(process.execPath, [join(repo, 'tools/fake-daemon.mjs'), '--scenario', scenario, '--socket', env.FELAN_BAR_SOCKET], { env, stdio: ['ignore', 'pipe', 'pipe'] });
        let daemonOutput = '';
        daemon.stdout.on('data', chunk => { daemonOutput += chunk; });
        daemon.stderr.on('data', chunk => { daemonOutput += chunk; });
        daemon.on('error', error => errors.push(error.message));
        await until(() => {
          if (daemon.exitCode !== null || daemon.signalCode !== null) throw new Error(`fake daemon exited: ${daemonOutput}`);
          return daemonOutput.includes('FELAN_BAR_SOCKET=');
        }, 'fake daemon');
      }
      output = await new Promise((done, reject) => {
        qs = tracked('quickshell', ['-p', harness, '--no-color'], { env, cwd: repo, stdio: ['ignore', 'pipe', 'pipe'] });
        let text = '';
        const timer = setTimeout(() => { errors.push('Quickshell timed out'); qs.kill('SIGKILL'); }, 60_000);
        const read = chunk => {
          text += chunk;
          if (/qml:\s+(ALL OK|\d+ FAILED)/.test(text) || qmlError.test(text)) qs.kill('SIGTERM');
        };
        qs.stdout.on('data', read);
        qs.stderr.on('data', read);
        qs.once('error', error => { clearTimeout(timer); reject(error); });
        qs.once('close', () => { clearTimeout(timer); done(text.replace(/\x1b\[[0-9;]*m/g, '')); });
      });
      errors.push(...output.split('\n').filter(line => qmlError.test(line)));
      if (interrupted) errors.push('QML harness interrupted');
      await until(() => jsonLines(join(fixture, 'pids.jsonl')).filter(row => row.role === 'bridge').every(row => !alive(row.pid)), 'bridge cleanup');
      const events = jsonLines(join(fixture, 'voice.jsonl'));
      const commands = events.filter(row => row.event === 'command').map(row => row.command);
      const cli = jsonLines(join(fixture, 'cli.jsonl'));
      const expectedVoices = { running: 1, waiting: 1, 'voice-race': 1, 'voice-error': 1, 'voice-settings': 1 }[scenario] ?? 0;
      assert.equal(events.filter(row => row.event === 'launch').length, expectedVoices, 'one fake background engine, never an idle/old/live launch');
      assert.equal(cli.filter(args => args[0] === 'voice').length, expectedVoices, 'CLI background launch count');
      assert.ok(cli.every(args => ['daemon status --json', 'update --check --json', 'voice --background'].includes(args.join(' '))), 'only allowlisted CLI commands');
      if (expectedVoices) {
        assert.ok(events.some(row => row.event === 'hello' && row.frame.protocol === 1), 'real bridge completes voice v1 handshake');
        assert.equal(events.filter(row => row.event === 'connect').length, events.filter(row => row.event === 'disconnect').length, 'all control peers disconnected');
        const status = events.filter(row => row.event === 'status').at(-1)?.status;
        assert.equal(status?.micMuted, true, 'fake engine confirms final microphone release');
        assert.equal(status?.mode, 'idle', 'fake engine confirms final call end');
        if (scenario === 'waiting') assert.deepEqual(commands.slice(0, 2), [{ type: 'focus', session: 's1' }, { type: 'call.start' }], 'focus acknowledgement precedes call start');
        if (scenario === 'voice-race') assert.equal(commands.filter(cmd => cmd.type === 'key' && cmd.action === 'down').length, 1, 'released cold press never replays');
        if (scenario === 'voice-error') assert.equal(commands.filter(cmd => cmd.type === 'call.start').length, 2, 'retry starts one new call');
        if (scenario === 'voice-settings') {
          const firstDisconnect = events.findIndex(row => row.event === 'disconnect');
          assert.ok(firstDisconnect > 0 && events.slice(0, firstDisconnect).every(row => !row.command || row.command.type === 'settings'), 'settings alone never activate the microphone or end a shared call');
          assert.deepEqual(commands.filter(cmd => cmd.type !== 'settings').map(cmd => cmd.type), ['call.start', 'focus', 'call.end']);
          assert.ok(!commands.some(cmd => cmd.type === 'key'), 'Talk key writes never send an engine key command');
          assert.ok(commands.some(cmd => cmd.settings?.voice === null) && commands.some(cmd => cmd.settings?.language === null), 'resets explicitly clear both settings');
          const reads = jsonLines(join(fixture, 'daemon.jsonl')).filter(row => row.event === 'request');
          assert.ok(reads.some(row => row.op === 'config.get'), 'settings read the real daemon path');
          assert.ok(reads.filter(row => row.op === 'config.get').every(row => JSON.stringify(row.params) === '{"scope":"global"}'), 'settings read only global config');
          assert.ok(reads.some(row => row.op === 'host.voice.models'), 'settings read advertised model choices');
          const desktop = jsonLines(join(fixture, 'desktop.jsonl')).filter(row => row.kind === 'hyprctl');
          assert.ok(desktop.every(row => ['-j binds', '-j configerrors', 'reload', styleQuery].includes(row.args.join(' '))), 'only private compositor inspection/reload');
          assert.deepEqual(desktop.filter(row => row.args[0] === 'reload').map(row => row.active),
            ['right-option', 'CTRL + SHIFT + SPACE', 'F8', 'CTRL + SHIFT + SPACE', 'off'], 'real writer switch, failed reload, rollback and Off');
        }
      }
      const launched = existsSync(launches) ? readFileSync(launches, 'utf8') : '';
      const wanted = scenario === 'running' ? `${folders}/gamma --app-id=org.omarchy.agent felan\n${cwd} --app-id=org.omarchy.agent felan --session s4\n`
        : scenario === 'old' ? `${repo} felan update\n` : '';
      assert.equal(launched, wanted, 'only explicit fake terminal actions, with actual daemon cwd/session');
    } catch (error) {
      errors.push(error.stack ?? String(error));
    } finally {
      await stopChild(qs);
      await stopChild(daemon);
      const processes = jsonLines(join(fixture, 'pids.jsonl'));
      for (const { pid } of processes) if (alive(pid)) {
        // These PIDs were recorded by our wrappers, not discovered on the desktop.
        try { process.kill(pid, 'SIGTERM'); } catch (error) { if (error.code !== 'ESRCH') throw error; }
      }
      try { await until(() => processes.every(row => !alive(row.pid)), 'fixture process cleanup'); }
      catch (error) {
        errors.push(error.message);
        for (const { pid } of processes) if (alive(pid)) process.kill(pid, 'SIGKILL');
        await until(() => processes.every(row => !alive(row.pid)), 'forced fixture process cleanup');
      }
      if (shots) {
        writeFileSync(join(shots, `${scenario}.log`), output + '\n' + errors.join('\n'));
        for (const name of ['voice', 'cli', 'desktop', 'daemon']) if (existsSync(join(fixture, `${name}.jsonl`)))
          copyFileSync(join(fixture, `${name}.jsonl`), join(shots, `${scenario}-${name}.jsonl`));
      }
    }
    const checks = [...output.matchAll(/qml:\s+(ok|FAIL)\s+(.*)$/gm)];
    if (process.env.FELAN_BAR_VERBOSE) console.log(output);
    console.log(`${scenario}: ${checks.filter(c => c[1] === 'ok').length} passed, ${checks.filter(c => c[1] === 'FAIL').length} failed`);
    for (const check of checks.filter(c => c[1] === 'FAIL')) console.log(`  FAIL ${check[2]}`);
    for (const error of errors) console.log(`  ${error.trim()}`);
    if (!/qml:\s+ALL OK/.test(output) || errors.length) {
      failed++;
      if (!checks.length) console.log(output.slice(-3000));
    }
  }
} finally {
  process.off('SIGINT', onSignal);
  process.off('SIGTERM', onSignal);
  rmSync(work, { recursive: true, force: true });
}
if (shots) console.log(`pictures in ${shots}`);
process.exitCode = failed ? 1 : 0;
