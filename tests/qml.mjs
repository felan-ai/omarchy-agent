#!/usr/bin/env node
// Runs the real Panel.qml in an offscreen Quickshell against the fake daemon,
// once per scenario, and fails on any failed check or QML error.
//
//   node tests/qml.mjs [--shots <dir>] [--theme <omarchy theme>] [--live]
//
// --live skips the fake daemon and connects to this machine's own through the
// installed felan, read-only, to see the panel with real data.
//
// Needs quickshell and Omarchy's shell modules (OMARCHY_SHELL, default
// /usr/share/omarchy/shell). With --shots it saves a PNG of each state, in
// the current theme or the named one (e.g. flexoki-light).

import { spawn, spawnSync } from 'node:child_process';
import { cpSync, mkdtempSync, mkdirSync, rmSync, symlinkSync, writeFileSync, chmodSync, copyFileSync, readdirSync, readFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const repo = resolve(fileURLToPath(new URL('..', import.meta.url)));
const shell = process.env.OMARCHY_SHELL ?? '/usr/share/omarchy/shell';
const option = name => {
  const index = process.argv.indexOf(name);
  return index > 0 ? process.argv[index + 1] : '';
};
const shots = option('--shots') ? resolve(option('--shots')) : '';
const theme = option('--theme');
const live = process.argv.includes('--live');
if (shots) mkdirSync(shots, { recursive: true });

// A check that cannot run fails: a skip that reads as a pass lets QML errors ship.
if (spawnSync('quickshell', ['--version']).status !== 0) throw new Error('quickshell is not installed');

const work = mkdtempSync(join(tmpdir(), 'felan-bar-qml-'));
let failed = 0;

try {
  // The harness: the plugin beside a shell.qml, with qs.Commons and qs.Ui as
  // Omarchy ships them but for the layer-shell popup.
  const harness = join(work, 'harness');
  mkdirSync(harness);
  for (const name of readdirSync(join(repo, 'plugin'))) {
    // Panel.qml extends qs.Ui's Panel; beside it under its own name it would resolve to itself.
    cpSync(join(repo, 'plugin', name), join(harness, name === 'Panel.qml' ? 'BarPanel.qml' : name), { recursive: true });
  }
  copyFileSync(join(repo, 'tests/qml/shell.qml'), join(harness, 'shell.qml'));
  symlinkSync(join(shell, 'Commons'), join(harness, 'Commons'));
  cpSync(join(shell, 'Ui'), join(harness, 'Ui'), { recursive: true, verbatimSymlinks: true });
  copyFileSync(join(repo, 'tests/qml/KeyboardPanel.qml'), join(harness, 'Ui/KeyboardPanel.qml'));

  // `felan` as the panel calls it: status names the fake daemon's socket.
  const bin = join(work, 'bin');
  mkdirSync(bin);
  writeFileSync(join(bin, 'felan'), `#!/bin/sh
case "$1 $2" in
"daemon status") printf '{"running":true,"endpoint":"%s","clientVersion":"0.41.0","daemonVersion":"0.9.0"}\\n' "$FELAN_BAR_SOCKET" ;;
"update --check") echo '{"current":"0.41.0","latest":"0.42.0","updateAvailable":true,"command":"felan update"}' ;;
*) exit 1 ;;
esac
`);
  chmodSync(join(bin, 'felan'), 0o755);
  // The terminal a session opens in: it notes where and what, and opens nothing.
  writeFileSync(join(bin, 'omarchy-launch-tui'), `#!/bin/sh
printf '%s %s\\n' "$PWD" "$*" >> "$FELAN_BAR_LAUNCHES"
`);
  chmodSync(join(bin, 'omarchy-launch-tui'), 0o755);

  // Folders for the picker: three to list, a link to one, one hidden, and a
  // file it leaves out.
  const folders = join(work, 'folders');
  for (const name of ['agate', 'Beta', 'gamma/deep', '.hidden']) mkdirSync(join(folders, name), { recursive: true });
  symlinkSync(join(folders, 'gamma'), join(folders, 'link'));
  writeFileSync(join(folders, 'notes.txt'), '');

  // A home whose current Omarchy theme is the one asked for.
  let home = process.env.HOME;
  if (theme) {
    home = join(work, 'home');
    mkdirSync(join(home, '.local/state/omarchy/current'), { recursive: true });
    symlinkSync(join(shell, '../themes', theme), join(home, '.local/state/omarchy/current/theme'));
  }

  for (const scenario of live ? ['live'] : ['running', 'waiting', 'limit', 'old']) {
    const daemon = live ? null : spawn(process.execPath, [join(repo, 'tools/fake-daemon.mjs'), '--scenario', scenario], { stdio: ['ignore', 'pipe', 'inherit'] });
    const socket = live ? '' : await new Promise((done, fail) => {
      daemon.stdout.on('data', chunk => {
        const match = /FELAN_BAR_SOCKET=(\S+)/.exec(String(chunk));
        if (match) done(match[1]);
      });
      daemon.on('exit', () => fail(new Error('the fake daemon exited')));
    });

    const runtime = mkdtempSync(join(work, 'runtime-'));
    const launches = join(runtime, 'launches');
    const env = { ...process.env, HOME: home, QT_QPA_PLATFORM: 'offscreen', QT_QUICK_BACKEND: 'software', XDG_RUNTIME_DIR: runtime,
      PATH: live ? process.env.PATH : `${bin}:${process.env.PATH}`, FELAN_BAR_SOCKET: socket, FELAN_BAR_SCENARIO: scenario, FELAN_BAR_SHOTS: shots, FELAN_BAR_THEME: theme,
      FELAN_BAR_FOLDERS: folders, FELAN_BAR_LAUNCHES: launches };
    for (const name of ['WAYLAND_DISPLAY', 'DISPLAY', 'QT_QPA_PLATFORMTHEME']) delete env[name];

    const output = await new Promise(done => {
      const qs = spawn('quickshell', ['-p', harness], { env, stdio: ['ignore', 'pipe', 'pipe'] });
      let text = '';
      const timer = setTimeout(() => qs.kill(), 40_000);
      const read = chunk => {
        text += chunk;
        if (/qml:\s+(ALL OK|\d+ FAILED)/.test(text.replace(/\x1b\[[0-9;]*m/g, ''))) qs.kill();
      };
      qs.stdout.on('data', read);
      qs.stderr.on('data', read);
      qs.on('exit', () => { clearTimeout(timer); done(text.replace(/\x1b\[[0-9;]*m/g, '')); });
    });
    daemon?.kill();

    const checks = [...output.matchAll(/qml:\s+(ok|FAIL)\s+(.*)$/gm)];
    // QML that fails to load or a binding that throws is a failure even when every check passes.
    if (process.env.FELAN_BAR_VERBOSE) console.log(output);
    const errors = output.split('\n').filter(line => /(ERROR|WARN).*(\.qml|\.js):\d+/.test(line) || /TypeError|ReferenceError|is not defined|Cannot assign/.test(line));
    // Only the folder picker starts a session, in the folder picked.
    const launched = existsSync(launches) ? readFileSync(launches, 'utf8') : '';
    const wanted = scenario === 'running' ? `${folders}/gamma --app-id=org.omarchy.agent felan\n` : '';
    if (!live && launched !== wanted) {
      errors.push(`launched ${JSON.stringify(launched)}, wanted ${JSON.stringify(wanted)}`);
    }
    const passed = /qml:\s+ALL OK/.test(output);
    console.log(`${scenario}: ${checks.filter(c => c[1] === 'ok').length} passed, ${checks.filter(c => c[1] === 'FAIL').length} failed`);
    for (const check of checks.filter(c => c[1] === 'FAIL')) console.log(`  FAIL ${check[2]}`);
    for (const line of errors) console.log(`  ${line.trim()}`);
    if (!passed || errors.length) {
      failed++;
      if (!checks.length) console.log(output.slice(-3000));
    }
  }
} finally {
  rmSync(work, { recursive: true, force: true });
}

if (shots) console.log(`pictures in ${shots}`);
process.exit(failed ? 1 : 0);
