# Felan for Omarchy

Makes [Felan Code](https://github.com/felan-ai/felan) the default coding agent
in [Omarchy](https://omarchy.org), and adds a Felan panel to the bar: the
daemon's state, the sessions that need you or are running, and the weekly
limits of your subscriptions.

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
| `--no-default` | Add Felan under _Setup > Default Agent_ without choosing it |
| `--skip-felan` | Don't install Felan when it is missing |
| `--yes` | Don't ask; without `--bar` this adds the panel next to Agents |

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
  theme's urgent color when a session needs your answer. Click to open, right
  click for a new session, middle click to refresh.
- **Header**: the daemon's state in one line, a new-session button, a
  new-session-in-a-folder button, and the daemon controls (versions, counts,
  Restart, Stop, Logs, or Start when it is stopped).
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
update check is `felan update --check`.

Subscription limits need a Felan release with the daemon's
`host.subscriptions` request. With an older one, the panel shows sessions and
controls, and says the limits need a newer Felan.

## Development

```bash
node --test tests/              # the panel's logic
bash tests/installer.test.sh    # install and uninstall in a throwaway HOME
node tests/qml.mjs --shots /tmp/felan-bar   # the real panel, offscreen, against a fake daemon
node tests/qml.mjs --live --shots /tmp/felan-bar  # the same against this machine's daemon, read-only
```

`tests/qml.mjs` needs `quickshell` and Omarchy's shell modules
(`OMARCHY_SHELL`, default `/usr/share/omarchy/shell`). `--theme flexoki-light`
renders a light theme. `tools/fake-daemon.mjs` serves the daemon's protocol
with fixed data for working on the panel.

To work on the panel in your bar, run `./install.sh` from your checkout. The
plugin link then points at it, and Omarchy reloads the plugin when a file
under it is saved.

## License

MIT
