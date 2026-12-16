# Felan for Omarchy

Makes [Felan Code](https://github.com/felan-ai/felan) the default coding agent
in [Omarchy](https://omarchy.org), and adds a Felan panel to the bar: the
daemon's state, the sessions that need you or are running, the weekly
limits of your subscriptions, and Felan Voice.

## Install

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/felan-ai/omarchy-agent/main/install.sh)
```

or from a checkout:

```bash
git clone https://github.com/felan-ai/omarchy-agent.git
cd omarchy-agent
./install.sh
```

The installer asks whether to put the Felan panel in place of Omarchy's
Agents panel, next to it, or not at all. Then log out and back in once.

| Option | Effect |
| --- | --- |
| `--bar replace` | Put the Felan panel in the bar in place of the Agents panel |
| `--bar add` | Put it next to the Agents panel |
| `--bar skip` | Leave the bar alone |
| `--voice-key right-option` | Replace Right Option dictation with Felan Voice; opt-in |
| `--voice-key off` | Remove that override; Omarchy's bindings apply again |
| `--no-default` | Add Felan under _Setup > Default Agent_ without choosing it |
| `--skip-felan` | Don't install Felan when it is missing |
| `--yes` | Don't ask; without `--bar` this adds the panel next to Agents |

Omitting `--voice-key` leaves keyboard bindings alone, including an earlier
opt-in. Voice needs the Felan panel enabled; `--bar skip` does not add it.

Running it again is safe. `./uninstall.sh` undoes it and leaves Felan
installed; run it in your desktop session, since the bar is changed through
the running shell (outside one it says what is left and finishes on the next
run).

The overrides and the panel are links into the checkout the installer ran
from: `~/.local/share/felan-omarchy` for the one-line install, or your clone.
Keep it, or run `./uninstall.sh` before deleting it.

## What it changes

Omarchy launches agents from a fixed list. Two small commands add Felan to it
and hand every other agent to Omarchy's own commands, so Omarchy updates keep
working for them:

- `omarchy-agent` and `omarchy-default-agent`, linked into
  `~/.local/share/omarchy-user/bin`.
- That directory first on `PATH`, in `~/.config/uwsm/env`,
  `~/.config/hypr/hyprland.lua` and `~/.bashrc`. Each addition sits between
  `felan-omarchy` marker comments, so uninstalling removes exactly those
  lines. A file that already puts the directory on `PATH` is left alone.
- _Setup > Default Agent > Felan_ in `~/.config/omarchy/extensions/omarchy-menu.jsonc`.
  A menu file laid out differently from Omarchy's template is left alone, and
  the installer prints the line to add.
- `felan` in `~/.config/omarchy/defaults/agent`. The previous default is
  restored on uninstall.
- The panel plugin, linked into `~/.config/omarchy/plugins/felan.bar` and
  placed with `omarchy bar put` (and `omarchy plugin disable omarchy.agents`
  to replace Agents).
- Only after choosing a desktop **Talk key** or using `--voice-key`: a
  separately marked `felan-omarchy voice-key` block in
  `~/.config/hypr/bindings.lua`, with rollback metadata in
  `${XDG_STATE_HOME:-$HOME/.local/state}/felan-omarchy/state`.
- Felan itself, when missing: `npm install --global @felan-ai/felan` with
  Omarchy's mise-managed Node. That is the install `felan update` supports.

Everything that starts the default agent finds Felan this way: the
<kbd>Super</kbd> <kbd>Shift</kbd> <kbd>Ctrl</kbd> <kbd>A</kbd> binding, the `a`
alias, the agent console, the Agents panel's start button and
`omarchy agent prompt`. Two spellings can't be reached: `omarchy agent` and
`omarchy default agent felan` run Omarchy's own files directly. Use
`omarchy-agent` and the _Setup > Default Agent_ menu instead.

## The panel

- **Bar icon**: Felan's mark. Dimmed when the daemon is stopped, in the
  theme's urgent color when a session needs your answer, Voice reports its
  microphone on, or Voice fails. Voice otherwise uses the accent while active
  or held. Click to open, right click for a new session, middle click to refresh.
- **Header**: the daemon's state in one line, a new-session button, a
  new-session-in-a-folder button, and **More (⋯)**. More opens an in-panel
  menu with **Settings…**, **Show logs**, **Restart daemon**, and **Stop daemon**.
  When the daemon is stopped, **Start daemon** stays on the main panel.
- **Notice**: the one thing that needs you, if anything. A session waiting
  for an answer, or a Felan update, which opens `felan update` in a terminal.
- **Sessions**: the five most relevant, waiting and running first, with
  subagents counted on their session. Click one to open it. **All sessions**
  searches every session in every folder, by title and folder; each opens in
  its own folder.
- **New session in a folder**: a folder picker that starts at your home
  folder. Type to filter, <kbd>Enter</kbd> or <kbd>→</kbd> goes into a folder,
  <kbd>←</kbd> or <kbd>Backspace</kbd> goes up, and the path above the list
  goes back up with a click. **New session in …** starts Felan in the folder
  you're in; <kbd>Shift</kbd> <kbd>Enter</kbd>, a Shift-click or the row's
  **+** starts it in the folder under the cursor. Hidden folders show when the
  filter starts with a dot.
- **Weekly limits**: one tile per subscription on a single line, with its
  weekly limit. When a shorter limit, such as the 5-hour one, reaches 75% and
  is above the weekly one, the tile shows that limit instead, since it is the
  one about to stop you. Click a tile for every limit and when each resets.
  Codex shows a sign-in tile until you sign in, and **+** offers the other
  subscriptions Felan can sign in to.

The arrow keys, <kbd>Enter</kbd> and <kbd>Esc</kbd> work throughout; <kbd>r</kbd>
refreshes, <kbd>n</kbd> starts a session, <kbd>f</kbd> picks a folder for one
and <kbd>/</kbd> searches all sessions. In the search and the folder picker,
<kbd>Esc</kbd> clears what you typed, then goes back.

The panel talks to Felan's daemon over its local socket, which only your user
can open, and runs the `felan` CLI to start, stop, restart and update it. It
makes no network requests of its own: usage comes from the daemon, and the
update check is `felan update --check`. Voice uses Felan's separate engine
and native audio helper to connect to the voice provider.

Subscription limits need a Felan release with the daemon's
`host.subscriptions` request. With an older one, the panel shows sessions and
controls, and says the limits need a newer Felan.

## Voice

Open the Felan panel and choose **Start call** for a hands-free call, or
hold **Hold to talk** for one turn. Wait for **Microphone on** before
speaking. Opening the panel alone never starts audio.

Voice needs a daemon with `host.voice.connect`, working audio input and
output, and `felan`, Node and `setsid` (util-linux) on the desktop's `PATH`.
Verified against Felan 0.44.5 with simulated audio and sessions, not a live
provider. In Felan, use `/login` to sign in to OpenAI Codex with ChatGPT;
choose Voice settings in the panel. `/voice setup` remains available in
Felan. Without saved settings, Felan uses the first available voice model.

**Privacy:** Felan sends audio and session context to the voice provider.
Spoken instructions can change real sessions. The panel shows Felan's input
state, not the system microphone setting. There is no per-call mute in
protocol v1. During a call, the microphone stays on even while Felan speaks.
Use **End call** to hang up or your device's mute control for privacy.

### Voice settings

Choose **More (⋯) → Settings…** in the panel, or press <kbd>Ctrl</kbd>
<kbd>,</kbd> from its home view. On a current daemon, settings read the global
Voice config and model choices through the panel's existing daemon connection;
no bridge or engine is needed just to browse. **Talk key** stays available
while Voice choices load and controls a separate desktop binding.

During an active call, settings reuse the existing engine connection. Older
Voice-capable daemons, or failed or timed-out settings reads, fall back to the
bridge, which may start the background engine to load choices. Browsing or
saving settings does not start audio; an existing call keeps running.

| Setting | Choices and default without saved settings |
| --- | --- |
| **Voice model** | The models Felan advertises; the first available model is the default. Signed-out models are disabled with a reason. This row appears only when there is more than one model; 0.44.5 advertises GPT-Live. |
| **Voice** | **Provider default**, or a voice for the selected model. GPT-Live advertises 26 voices and defaults to `cove`. The row is hidden if the model has no voice choices. |
| **Language** | **Auto** (answer in the language you speak), or one of Felan's 17 supported languages, including Bulgarian. |
| **Session updates** | **Speak right away** (default), or **Wait until I next speak**. The first delivers pending updates when the conversation allows; the second waits for your next spoken turn. |
| **Talk key** | The desktop shortcut, or **Panel button only** when no managed binding is installed. See below. |

Select a row, type to filter its choices, use the arrow keys to move, then
click or press <kbd>Enter</kbd> to choose. <kbd>Esc</kbd> clears the filter,
returns to settings, then returns home. **Provider default** and **Auto**
clear the saved voice and language overrides.

If the bridge is not already connected, the first change to a Voice preference
starts it and, if needed, the engine to save the change.
Felan saves model, voice, language and session-update choices automatically
to its global Voice settings, shared with its terminal clients. **Saving…**
stays until Felan confirms the change; errors appear in settings without
ending a healthy call. A new model, voice or language applies from the next
connection; end and restart a call to use it. Session-update delivery changes
apply to the current connection too.
The call controls and captions stay available at the bottom while you browse
settings.

**Voice login** shows the provider; use `/login` to change sign-in.

### Talk key

Choose **More (⋯) → Settings… → Talk key**: **Panel button only**,
**Right Option ⌥** (Right Alt), **F1–F12**, **Ctrl+Alt+V**,
**Ctrl+Shift+Space**, or **Super+Shift+V**. The panel buttons work without a
shortcut. Opening settings or browsing the picker never changes bindings.

End the call and release any held key before changing the shortcut.
Conflicting shortcuts are disabled, not silently replaced. Replacing
Omarchy's stock Right Option dictation needs an extra confirmation. Choose
an available alternative or **Panel button only** to keep Right Option for
dictation; switching away from Felan's Right Option binding restores it.
If applying a choice fails, settings show an error rather than a new selection.

- **Hold** the chosen key or chord for at least 250 ms to talk. Release to
  mute input. Releasing while connecting cancels the start. Holds time out
  after 30 seconds.
- **Double-tap** within 400 ms to start or end a call. A single tap does
  nothing. With Right Option on AltGr layouts, Omarchy waits for a long press
  to protect typing, so use **Start call** if taps don't reach the panel.
- **Alt + Space** still toggles dictation. **Talk key** never changes the
  independent Voice key in the standalone `felan voice` terminal.

To remove Felan's desktop shortcut and restore the previous bindings, choose
**Panel button only**. From the checkout, you can instead end Voice and run
`bash voice-key.sh off`, then `hyprctl reload` and `hyprctl configerrors`
(which should be empty). Uninstall also removes the override. Damaged
markers must be repaired before it can be removed safely.

The installer still accepts only `--voice-key right-option` and
`--voice-key off`; choose the other shortcuts in settings.

### Calls and sessions

When starting Voice, the panel focuses a single waiting session if the
engine recognizes it; otherwise it keeps the engine's focus. While Voice is
active, type in **All sessions** to focus the highlighted result, and use
the arrows or pointer to choose another. An empty search does not retarget
Voice, and searching never starts audio. <kbd>Enter</kbd> opens the selected
session's terminal. You can also name a session in your spoken request or
click the focused session title to open it. Ordinary questions can be
answered by voice; approvals and setup stay in Felan.

Calls, controls and recent **You**, **Felan** and **Action** captions stay in
the agent panel. The footer keeps **End call** visible while the session
list scrolls, including in search, the folder picker and settings. Captions
show the four latest entries and scroll when needed.

Closing the panel keeps a call running without opening another window or
taking keyboard focus. Only the bar's microphone indicator and tooltip
remain; reopen the panel for captions and **End call** to stop. After
push-to-talk, releasing mutes input and Felan keeps the connection warm for
about a minute; **Dismiss** closes it sooner. **Start call again** retries
a failed connection as a hands-free call. With a desktop Talk key,
double-tapping it also ends a call while the panel is closed.

The panel shares the engine with Felan's terminal clients. **End call**
ends the shared call. Locking the desktop or reloading the owning plugin
stops holds and calls started by that controller, without resuming them
on unlock or reload. Calls started elsewhere may continue.

### How it connects

For settings browsing, `Voice.qml` uses `config.get` with global scope and
`host.voice.models` when the daemon advertises both operations.
`plugin/voice-bridge.mjs` attaches on demand for calls, push-to-talk,
preference saves or the settings fallback, starting `felan voice --background`
if needed. The engine's private socket is
`${FELAN_AGENT_DIR:-$HOME/.felan}/voice/control.sock`, with a hashed
temporary-directory fallback for long paths. The bridge checks ownership
and permissions and speaks the newline-delimited Voice v1 protocol. It
passes key, call, focus and settings commands, public choices, status and
captions, never audio or the terminal's key setting.

`omarchy-shell felan.bar voiceStatus` reports `off`, `ptt` (including warm
input-muted connections), or `call` for this panel. `voiceDown` and
`voiceUp` are real input events, not diagnostic commands.

## Development

```bash
node --test tests/              # model, bridge and controller tests
bash tests/installer.test.sh    # throwaway HOME; needs jq and Lua
node tests/qml.mjs --shots "$(mktemp -d /tmp/felan-bar-dark.XXXXXX)"
node tests/qml.mjs --theme flexoki-light --shots "$(mktemp -d /tmp/felan-bar-light.XXXXXX)"
omarchy plugin validate "$PWD/plugin"
git diff --check
```

The offscreen controller tests use Quickshell and `setsid`; without
Quickshell they skip. `tests/qml.mjs` also needs Omarchy's shell modules
(`OMARCHY_SHELL`, default `/usr/share/omarchy/shell`). `--theme flexoki-light`
renders a light theme. These QML runs use the real panel and bridge with
private fixture homes, sockets, a closed fixture `PATH`, and fake daemon and
Voice services. They cover settings, search focus, panel-only controls and
captions, release races and cleanup without changing desktop bindings or
using a microphone, real sessions or a live provider. `--live` is a separate
read-only daemon check and does not exercise Voice; omit it for Voice tests.

To work on the panel in your bar, run `./install.sh` from your checkout.
End Voice before reloading. If Omarchy hasn't picked up a change through
the plugin link, run `omarchy-shell shell reloadPlugins`. If that plugin-only
reload leaves the old UI cached, or `omarchy-shell felan.bar voiceStatus`
still reports **Function not found**, restart the full shell with
`omarchy restart shell` in an unlocked session and check again. Restarting
Felan's daemon does not reload the panel code.

## License

MIT
