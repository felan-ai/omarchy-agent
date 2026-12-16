// On-demand desktop shortcut adapter. Never talks to the voice engine or daemon.
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { chmodSync, closeSync, fsyncSync, lstatSync, mkdirSync, mkdtempSync,
  openSync, readFileSync, renameSync, rmSync, unlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, isAbsolute, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const BEGIN = '-- >>> felan-omarchy voice-key >>>';
const END = '-- <<< felan-omarchy voice-key <<<';
const PRESS = 'Start Felan Voice';
const RELEASE = 'Release Felan Voice';
const choices = [
  { value: 'off' },
  { value: 'right-option', expression: 'ALT + Alt_R', key: 'alt_r', code: 108, mask: 8 },
  { value: 'Ctrl+Alt+V', expression: 'CTRL + ALT + V', key: 'v', code: 55, mask: 12 },
  { value: 'Ctrl+Shift+Space', expression: 'CTRL + SHIFT + SPACE', key: 'space', code: 65, mask: 5 },
  { value: 'Super+Shift+V', expression: 'SUPER + SHIFT + V', key: 'v', code: 55, mask: 65 },
  ...Array.from({ length: 12 }, (_, i) => ({
    value: `F${i + 1}`, expression: `F${i + 1}`, key: `f${i + 1}`,
    code: i < 10 ? 67 + i : 95 + i - 10, mask: 0,
  })),
];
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

class Failure extends Error {}
const fail = code => { throw new Failure(code); };
const command = (name, args, timeout = 5000) => {
  const result = spawnSync(name, args, {
    encoding: 'utf8', timeout, maxBuffer: 2 * 1024 * 1024, stdio: ['ignore', 'pipe', 'pipe'],
    // Noninteractive bash must not source an environment-supplied script.
    env: { ...process.env, BASH_ENV: '/dev/null', ENV: '/dev/null' },
  });
  if (result.error || result.signal || result.status !== 0) throw new Error('Command failed');
  return result.stdout;
};

function probe() {
  const binds = JSON.parse(command('hyprctl', ['-j', 'binds']));
  if (!Array.isArray(binds) || !binds.every(bind => bind && typeof bind === 'object'
    && typeof bind.key === 'string' && Number.isInteger(bind.modmask) && bind.modmask >= 0
    && typeof bind.release === 'boolean'
    && (bind.keycode === undefined || (Number.isInteger(bind.keycode) && bind.keycode >= 0))
    && (bind.description === undefined || typeof bind.description === 'string')
    && ['ignore_mods', 'ignoremods', 'catch_all'].every(flag => bind[flag] === undefined || typeof bind[flag] === 'boolean')))
    throw new Error('Invalid bindings');
  return binds;
}

function configClean() {
  const errors = JSON.parse(command('hyprctl', ['-j', 'configerrors']));
  if (!Array.isArray(errors) || !errors.every(error => typeof error === 'string' && !error.trim()))
    throw new Error('Configuration errors');
}

function reload() {
  if (command('hyprctl', ['reload']).trim().toLowerCase() !== 'ok') throw new Error('Reload failed');
  configClean();
  return probe();
}

function snapshot(path) {
  // Refuse symlinked files and ancestors rather than following an unexpected target.
  for (let part = path;; part = dirname(part)) {
    let stat;
    try { stat = lstatSync(part); }
    catch (error) { if (error.code !== 'ENOENT') throw error; }
    if (stat && (stat.isSymbolicLink() || (part !== path && !stat.isDirectory())))
      throw new Error('Unsafe config path');
    if (stat && part !== path && ((stat.uid !== process.geteuid() && stat.uid !== 0)
      || ((stat.mode & 0o022) && !(stat.mode & 0o1000)))) throw new Error('Untrusted config directory');
    if (part === dirname(part)) break;
  }
  let stat;
  try { stat = lstatSync(path); }
  catch (error) { if (error.code === 'ENOENT') return { path, data: null }; throw error; }
  if (!stat.isFile() || stat.uid !== process.geteuid() || stat.nlink !== 1
    || stat.size > 2 * 1024 * 1024) throw new Error('Unsafe config file');
  const data = readFileSync(path);
  if (!Buffer.from(data.toString('utf8')).equals(data) || data.includes(0)) throw new Error('Invalid config text');
  const after = lstatSync(path);
  if (stat.ino !== after.ino || stat.dev !== after.dev || stat.ctimeMs !== after.ctimeMs
    || stat.mtimeMs !== after.mtimeMs || stat.size !== data.length) throw new Error('Config changed');
  return { path, data, mode: stat.mode & 0o777, ino: stat.ino, dev: stat.dev,
    mtime: stat.mtimeMs, ctime: stat.ctimeMs };
}

function same(a, b) {
  return a.data === null ? b.data === null : b.data !== null && a.data.equals(b.data)
    && ['mode', 'ino', 'dev', 'mtime', 'ctime'].every(field => a[field] === b[field]);
}

function body(choice) {
  return choice.value === 'right-option' ? rightOption
    : `o.bind_hold("${choice.expression}", "${PRESS}", "omarchy-shell felan.bar voiceDown", "${RELEASE}", "omarchy-shell felan.bar voiceUp")`;
}

function managed(data) {
  const text = data?.toString('utf8') ?? '';
  const starts = [...text.matchAll(/-- >>> felan-omarchy voice-key >>>/g)];
  const ends = [...text.matchAll(/-- <<< felan-omarchy voice-key <<</g)];
  if (!starts.length && !ends.length) return { value: 'off', outside: text };
  if (starts.length !== 1 || ends.length !== 1) throw new Error('Invalid managed block');
  const start = starts[0].index;
  const end = ends[0].index + END.length;
  if ((start && text[start - 1] !== '\n') || (end < text.length && text[end] !== '\n'))
    throw new Error('Invalid managed markers');
  const block = text.slice(start, end);
  const choice = choices.find(choice => choice.value !== 'off' && block === `${BEGIN}\n${body(choice)}\n${END}`);
  if (!choice) throw new Error('Edited managed block');
  return { value: choice.value, outside: text.slice(0, start) + text.slice(end + (text[end] === '\n' ? 1 : 0)) };
}

const keyIs = (bind, choice) => bind.key.toLowerCase() === choice.key
  || (bind.key === '' && bind.keycode === choice.code)
  || bind.key.toLowerCase() === `code:${choice.code}`;
const altGr = bind => bind.key.toLowerCase() === 'iso_level3_shift';
const own = (bind, value) => {
  const choice = choices.find(choice => choice.value === value);
  return value !== 'off' && choice && ((keyIs(bind, choice) && bind.modmask === choice.mask)
    || (value === 'right-option' && altGr(bind) && bind.modmask === 0))
    && bind.description === (bind.release ? RELEASE : PRESS) && !bind.submap;
};
const stock = bind => bind.key.toLowerCase() === 'alt_r' && bind.modmask === 8 && !bind.submap
  && bind.description === (bind.release ? 'Stop dictation (push-to-talk)' : 'Start dictation (push-to-talk)');

function conflict(choice, binds, current) {
  if (choice.value === 'off') return;
  // A catch-all in a temporary submap (e.g. Mission Control) only consumes
  // keys in that mode, not every function key on the desktop.
  const others = binds.filter(bind => !own(bind, current) && !(bind.catch_all && bind.submap
    && (bind.submap_universal === false || bind.submap_universal === 'false')));
  if (choice.value === 'right-option') {
    // The legacy writer unbinds both symbols. Never let it erase AltGr or personal mappings.
    const matches = others.filter(bind => keyIs(bind, choice) || altGr(bind) || bind.catch_all === true);
    if (!matches.length) return;
    if (matches.length === 2 && matches.every(stock) && matches.some(bind => bind.release)
      && matches.some(bind => !bind.release)) return 'dictation';
    return 'busy';
  }
  if (others.some(bind => (keyIs(bind, choice) || bind.catch_all === true)
    && (bind.modmask === choice.mask || bind.ignore_mods === true || bind.ignoremods === true))) return 'busy';
}

// Hyprland 0.57 reports display-only IDs for both forms of Lua binding.
// Preserve dispatcher names and real arguments, including workspace numbers.
function signature(bind) {
  const callback = /^function:\s*0x[\da-f]+$/i.test(bind.dispatcher);
  if (callback || /^HL\.Dispatcher\([a-zA-Z0-9_]+\)$/.test(bind.dispatcher)) {
    bind = { ...bind, dispatcher: callback ? 'function' : bind.dispatcher };
    if (/^\d+$/.test(bind.arg)) bind.arg = 'callback';
  }
  return JSON.stringify(Object.fromEntries(Object.keys(bind).sort().map(key => [key, bind[key]])));
}

function preserved(before, after) {
  const counts = new Map();
  for (const bind of after) {
    const key = signature(bind);
    counts.set(key, (counts.get(key) ?? 0) + 1);
  }
  return before.every(bind => {
    const key = signature(bind);
    const count = counts.get(key) ?? 0;
    counts.set(key, count - 1);
    return count > 0;
  });
}

function verified(value, binds) {
  const voice = binds.filter(bind => bind.description === PRESS || bind.description === RELEASE);
  if (value === 'off') return voice.length === 0;
  const choice = choices.find(choice => choice.value === value);
  if (!voice.every(bind => own(bind, value))) return false;
  const main = voice.filter(bind => keyIs(bind, choice));
  const extra = voice.filter(altGr);
  const pair = binds => binds.length === 2 && binds.some(bind => bind.release) && binds.some(bind => !bind.release);
  return pair(main) && (extra.length === 0 || (value === 'right-option' && pair(extra)));
}

function restore(original, written) {
  // Compare again immediately before replacement; never knowingly overwrite a user edit.
  if (!same(written, snapshot(original.path))) throw new Error('Config changed');
  if (original.data === null) {
    if (written.data !== null) unlinkSync(original.path);
    return;
  }
  if (same(original, written)) return;
  const directory = mkdtempSync(join(dirname(original.path), '.felan-voice-rollback-'));
  try {
    const temporary = join(directory, 'original');
    const fd = openSync(temporary, 'wx', original.mode);
    try { writeFileSync(fd, original.data); fsyncSync(fd); }
    finally { closeSync(fd); }
    chmodSync(temporary, original.mode);
    if (!same(written, snapshot(original.path))) throw new Error('Config changed');
    renameSync(temporary, original.path);
  } finally { rmSync(directory, { recursive: true, force: true }); }
}

function safeChanges(before, after, value) {
  const old = managed(before[0].data);
  const next = managed(after[0].data);
  if (next.value !== old.value && next.value !== value) return false;
  if (before[0].data !== null && after[0].data !== null && before[0].mode !== after[0].mode) return false;
  // The writer may add/remove a final separator, but must leave all personal text intact.
  if (old.outside !== next.outside && old.outside + '\n' !== next.outside
    && old.outside !== next.outside + '\n') return false;
  const personalState = data => (data?.toString('utf8') ?? '').split('\n')
    .filter(line => !/^voice_key_(created|added_newline)=/.test(line)).join('\n').replace(/\n$/, '');
  return personalState(before[1].data) === personalState(after[1].data);
}

function apply(choice, replace, paths, before, binds, current) {
  const collision = conflict(choice, binds, current);
  if (collision && !(collision === 'dictation' && replace)) fail(collision);
  if (current === choice.value) return { ok: true, value: current };
  const backup = mkdtempSync(join(tmpdir(), 'felan-voice-key-backup-'));
  chmodSync(backup, 0o700);
  let retain = false;
  try {
    before.forEach((file, index) => {
      if (file.data !== null) writeFileSync(join(backup, index === 0 ? 'bindings.lua' : 'state'), file.data, { mode: 0o600, flag: 'wx' });
    });
    if (!before.every(file => same(file, snapshot(file.path)))) fail('busy');
    let written;
    try {
      let writerFailed = false;
      try { command('bash', [fileURLToPath(new URL('../voice-key.sh', import.meta.url)), choice.value], 10000); }
      catch { writerFailed = true; }
      written = paths.map(snapshot);
      if (!safeChanges(before, written, choice.value)) throw new Error('Unexpected config edits');
      if (writerFailed || managed(written[0].data).value !== choice.value) throw new Error('Writer failed');
      const after = reload();
      const foreign = binds.filter(bind => !own(bind, current) && !(choice.value === 'right-option' && replace && stock(bind)));
      if (!verified(choice.value, after) || conflict(choice, after, choice.value) || !preserved(foreign, after)
        || !written.every(file => same(file, snapshot(file.path)))) throw new Error('Verification failed');
      return { ok: true, value: choice.value };
    } catch {
      try {
        if (!written || !safeChanges(before, written, choice.value)
          || !written.every(file => same(file, snapshot(file.path)))) throw new Error('Config changed');
        before.forEach((file, index) => restore(file, written[index]));
        const restored = reload();
        if (restored.length !== binds.length || !preserved(binds, restored)
          || !before.every(file => {
            const restored = snapshot(file.path);
            return file.data === null ? restored.data === null : restored.data !== null
              && file.data.equals(restored.data) && file.mode === restored.mode;
          })) throw new Error('Rollback verification failed');
      } catch { retain = true; fail('rollback'); }
      fail('failed');
    }
  } finally { if (!retain) rmSync(backup, { recursive: true, force: true }); }
}

function run(args) {
  const [action, value, confirmation] = args;
  const choice = choices.find(choice => choice.value === value);
  if (!((action === 'list' && args.length === 1) || (action === 'apply' && choice
    && (args.length === 2 || (args.length === 3 && confirmation === 'replace-dictation' && value === 'right-option'))))) fail('failed');
  const home = process.env.HOME;
  const state = process.env.XDG_STATE_HOME || (home && join(home, '.local/state'));
  if (!home || !isAbsolute(home) || !state || !isAbsolute(state)) fail('unavailable');
  const paths = [join(home, '.config/hypr/bindings.lua'), join(state, 'felan-omarchy/state')];
  let lock;
  if (action === 'apply') {
    const hash = createHash('sha256').update(paths.join('\0')).digest('hex').slice(0, 24);
    lock = join(tmpdir(), `felan-voice-key-${process.getuid()}-${hash}.lock`);
    try { mkdirSync(lock, { mode: 0o700 }); }
    catch (error) { fail(error.code === 'EEXIST' ? 'busy' : 'unavailable'); }
  }
  try {
    // Apply always reads fresh bindings under the lock, never the picker's snapshot.
    const before = paths.map(snapshot);
    const current = managed(before[0].data).value;
    const binds = probe();
    configClean();
    if (current !== 'off' && !verified(current, binds)) fail('unavailable');
    if (action === 'list') return { ok: true, choices: choices.map(choice => {
      const collision = conflict(choice, binds, current);
      return { value: choice.value, ...(collision ? { conflict: collision } : {}) };
    }) };
    return apply(choice, confirmation === 'replace-dictation', paths, before, binds, current);
  } finally { if (lock) rmSync(lock, { recursive: true, force: true }); }
}

let result;
try { result = run(process.argv.slice(2)); }
catch (error) { result = { ok: false, error: error instanceof Failure ? error.message : 'unavailable' }; }
process.stdout.write(JSON.stringify(result) + '\n');
process.exitCode = result.ok ? 0 : 1;
