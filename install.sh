#!/bin/bash

# Felan for Omarchy: makes Felan Omarchy's default coding agent and adds the
# Felan panel to the bar. Safe to run again; uninstall.sh undoes it.
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/felan-ai/omarchy-agent/main/install.sh)

set -euo pipefail

REPO_URL="https://github.com/felan-ai/omarchy-agent.git"
CHECKOUT="${FELAN_OMARCHY_HOME:-$HOME/.local/share/felan-omarchy}"

usage() {
  cat <<'EOF'
Usage: install.sh [--bar replace|add|skip] [--voice-key right-option|off] [--no-default] [--skip-felan] [--yes]

  --bar replace   Put the Felan panel in the bar in place of Omarchy's Agents panel
  --bar add       Put the Felan panel in the bar next to the Agents panel
  --bar skip      Leave the bar alone
  --voice-key right-option  Replace Right Option dictation with Felan Voice
  --voice-key off           Remove that override; Omarchy's bindings apply again
                           Omit --voice-key to leave keyboard bindings alone
  --no-default    Offer Felan under Setup > Default Agent without choosing it
  --skip-felan    Don't install Felan when it is missing
  --yes           Don't ask; without --bar this adds the panel next to Agents
EOF
}

bar_mode=""
voice_key=""
set_default=true
install_felan=true
assume_yes=false
args=("$@")

while (($#)); do
  case "$1" in
  --bar)
    bar_mode=${2:-}
    [[ $bar_mode =~ ^(replace|add|skip)$ ]] || {
      usage >&2
      exit 1
    }
    shift 2
    ;;
  --voice-key)
    voice_key=${2:-}
    [[ $voice_key =~ ^(right-option|off)$ ]] || {
      usage >&2
      exit 1
    }
    shift 2
    ;;
  --no-default)
    set_default=false
    shift
    ;;
  --skip-felan)
    install_felan=false
    shift
    ;;
  --yes | -y)
    assume_yes=true
    shift
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  *)
    usage >&2
    exit 1
    ;;
  esac
done

# Run from a checkout when this script is a file in one. Piped from curl it is
# not, so clone (or update) the managed checkout and run its copy; the current
# directory is never taken for a checkout.
source_dir=""
if [[ -n ${BASH_SOURCE[0]:-} && -f ${BASH_SOURCE[0]} ]]; then
  source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
fi
if [[ -z $source_dir || ! -f $source_dir/lib/common.sh || ! -f $source_dir/plugin/manifest.json ]]; then
  command -v git &>/dev/null || {
    echo "error: git is required" >&2
    exit 1
  }
  if [[ -d $CHECKOUT/.git ]]; then
    git -C "$CHECKOUT" pull --ff-only --quiet
  else
    git clone --quiet --depth 1 "$REPO_URL" "$CHECKOUT"
  fi
  exec bash "$CHECKOUT/install.sh" "${args[@]}"
fi

# shellcheck source=lib/common.sh
source "$source_dir/lib/common.sh"

interactive() { [[ $assume_yes == false && -t 0 && -t 1 ]] && command -v gum &>/dev/null; }

[[ -n ${OMARCHY_PATH:-} || -d /usr/share/omarchy ]] || die "this installs Felan into Omarchy, which was not found"
command -v jq &>/dev/null || die "jq is required"

# ---- Felan ------------------------------------------------------------------

if command -v felan &>/dev/null; then
  say "Felan $(felan --version 2>/dev/null || echo "") is installed"
elif [[ $install_felan == true ]]; then
  say "Installing Felan (npm install --global @felan-ai/felan)…"
  if command -v mise &>/dev/null; then
    mise where node &>/dev/null || mise install node
    mise exec node -- npm install --global @felan-ai/felan
    mise reshim
  else
    command -v npm &>/dev/null || die "npm is required to install Felan"
    npm install --global @felan-ai/felan
  fi
  hash -r
  command -v felan &>/dev/null || warn "Felan installed, but 'felan' is not on PATH yet; open a new terminal"
else
  warn "Felan is not installed; Omarchy can't launch it until it is"
fi

# ---- Omarchy command overrides ------------------------------------------------
# Omarchy's launcher knows a fixed list of agents. These two commands add Felan
# to it and hand every other agent to Omarchy's own, so they live in a bin
# directory placed ahead of Omarchy's on PATH.

mkdir -p "$USER_BIN"
for name in "${OVERRIDES[@]}"; do
  target="$USER_BIN/$name"
  # Anything there that isn't one of ours, a file or a link of the user's own,
  # is kept aside for uninstall to put back.
  if [[ -e $target || -L $target ]] && ! ours "$target"; then
    backup="$target.bak.$(date +%s)"
    mv "$target" "$backup"
    state_set "backup_$name" "$backup"
    warn "moved your existing $target to $backup; uninstall.sh puts it back"
  fi
  ln -sfn "$source_dir/bin/$name" "$target"
done
say "Linked Omarchy command overrides into $USER_BIN"

# Each place a PATH is built: the Hyprland session (uwsm), Hyprland itself, whose
# envs put Omarchy's bin first, and Bash. A file that already puts this
# directory on PATH, by hand or by an earlier run, is left as it is.
path_ready() { mentions "$1" "omarchy-user/bin"; }
path_added=0

if ! path_ready "$UWSM_ENV"; then
  mkdir -p "$(dirname "$UWSM_ENV")"
  touch "$UWSM_ENV"
  insert_block "$UWSM_ENV" "" "# $BLOCK_BEGIN
# Omarchy command overrides from Felan for Omarchy, ahead of Omarchy's own.
export PATH=\"\$HOME/.local/share/omarchy-user/bin:\$PATH\"
# $BLOCK_END"
  path_added=1
fi

if [[ -f $HYPR_CONFIG ]] && ! path_ready "$HYPR_CONFIG"; then
  insert_block "$HYPR_CONFIG" "" "-- $BLOCK_BEGIN
-- Omarchy command overrides from Felan for Omarchy. Omarchy's envs put its own
-- bin first, so put ours ahead of it.
do
  local user_bin = os.getenv(\"HOME\") .. \"/.local/share/omarchy-user/bin\"
  local kept = { user_bin }
  for entry in (os.getenv(\"PATH\") or \"/usr/local/bin:/usr/bin\"):gmatch(\"[^:]+\") do
    if entry ~= user_bin then table.insert(kept, entry) end
  end
  hl.env(\"PATH\", table.concat(kept, \":\"))
end
-- $BLOCK_END"
  path_added=1
fi

if ! path_ready "$BASHRC"; then
  touch "$BASHRC"
  # After Omarchy's environment bootstrap, which sets up PATH, and before the
  # early return for non-interactive shells.
  insert_block "$BASHRC" "env-bootstrap" "# $BLOCK_BEGIN
# Omarchy command overrides from Felan for Omarchy, ahead of Omarchy's own.
case \":\$PATH:\" in
  *\":\$HOME/.local/share/omarchy-user/bin:\"*) ;;
  *) export PATH=\"\$HOME/.local/share/omarchy-user/bin:\$PATH\" ;;
esac
# $BLOCK_END"
  path_added=1
fi
if ((path_added)); then
  say "Put $USER_BIN first on PATH (takes effect after logging in again)"
else
  say "$USER_BIN is already on PATH"
fi

# ---- Setup > Default Agent > Felan -------------------------------------------

# Built with jq so it is valid JSON whatever HOME holds; $HOME stays literal
# for the menu's shell to expand.
menu_entry=$(jq -cn \
  --arg checked '[[ "$(omarchy-default-agent)" == "felan" ]]' \
  --arg action '"$HOME/.local/share/omarchy-user/bin/omarchy-default-agent" felan' \
  '{icon: "󰚩", label: "Felan", checked: $checked, action: $action}')

if ! grep -qF '"setup.default.agent.felan"' "$MENU_FILE" 2>/dev/null; then
  if [[ ! -f $MENU_FILE ]]; then
    mkdir -p "$(dirname "$MENU_FILE")"
    template="${OMARCHY_PATH:-/usr/share/omarchy}/config/omarchy/extensions/omarchy-menu.jsonc"
    if [[ -f $template ]]; then cp "$template" "$MENU_FILE"; else printf '{\n}\n' >"$MENU_FILE"; fi
    state_set menu_created 1
  fi
  menu_line="  \"setup.default.agent.felan\": $menu_entry,"
  # First in the top-level object, with a trailing comma: Omarchy's reader
  # drops trailing commas and whole-line comments, so this parses whatever
  # follows. A file laid out any other way gets the line by hand instead.
  if menu_json "$MENU_FILE" | jq -e 'type == "object" and (has("items") | not)' &>/dev/null &&
    grep -qE '^[[:space:]]*[{][[:space:]]*$' "$MENU_FILE"; then
    cp "$MENU_FILE" "$MENU_FILE.felan-omarchy.tmp"
    insert_block "$MENU_FILE" '^[[:space:]]*[{][[:space:]]*$' "  // $BLOCK_BEGIN
$menu_line
  // $BLOCK_END"
    if menu_json "$MENU_FILE" | jq -e '."setup.default.agent.felan".label == "Felan"' &>/dev/null; then
      rm -f "$MENU_FILE.felan-omarchy.tmp"
      say "Added Felan to Setup > Default Agent"
    else
      mv "$MENU_FILE.felan-omarchy.tmp" "$MENU_FILE"
      warn "couldn't add Felan to $MENU_FILE safely; add this line to its entries by hand:"
      warn "$menu_line"
    fi
  else
    warn "$MENU_FILE isn't laid out the way this installer edits; add this line to its entries by hand:"
    warn "$menu_line"
  fi
fi

# ---- Default agent --------------------------------------------------------------

if [[ $set_default == true ]]; then
  current=$(cat "$AGENT_FILE" 2>/dev/null || true)
  if [[ $current != "felan" ]]; then
    state_set previous_agent "$current"
    mkdir -p "$(dirname "$AGENT_FILE")"
    printf 'felan\n' >"$AGENT_FILE"
  fi
  say "Felan is the default agent"
fi

# ---- Bar ------------------------------------------------------------------------

if [[ -z $bar_mode ]]; then
  if interactive; then
    choice=$(gum choose --header "Add the Felan panel to the bar?" \
      "Replace the Agents panel" "Add it next to the Agents panel" "Skip") || choice="Skip"
    case "$choice" in
    Replace*) bar_mode=replace ;;
    Add*) bar_mode=add ;;
    *) bar_mode=skip ;;
    esac
  else
    bar_mode=add
  fi
fi

if [[ $bar_mode != skip ]]; then
  mkdir -p "$PLUGINS_DIR"
  link="$PLUGINS_DIR/$PLUGIN_ID"
  [[ -e $link && ! -L $link ]] && die "$link exists and is not ours; move it away and run this again"
  ln -sfn "$source_dir/plugin" "$link"

  if shell_running; then
    # Placed once: a second run leaves the panel where it is.
    if ! on_bar "$PLUGIN_ID"; then
      if on_bar "$AGENTS_WIDGET"; then
        omarchy-bar put "$PLUGIN_ID" --before "$AGENTS_WIDGET" >/dev/null
      else
        omarchy-bar put "$PLUGIN_ID" >/dev/null
      fi
    fi
    if [[ $bar_mode == replace ]] && on_bar "$AGENTS_WIDGET"; then
      omarchy-plugin-disable "$AGENTS_WIDGET" >/dev/null
      state_set agents_replaced 1
      say "Replaced the Agents panel with the Felan panel"
    else
      say "Added the Felan panel to the bar"
    fi
  else
    hint="omarchy bar put $PLUGIN_ID --before $AGENTS_WIDGET"
    [[ $bar_mode == replace ]] && hint+=" && omarchy plugin disable $AGENTS_WIDGET"
    warn "the Omarchy shell isn't running, so the bar was not changed. In your desktop session, run:"
    warn "  $hint"
  fi
fi

# Don't displace dictation if the CLI or panel installation failed.
if [[ -n $voice_key ]]; then set_voice_key "$voice_key"; fi

say ""
if ((path_added)); then
  say "Done. Log out and back in once so Omarchy's keybinding and menus find Felan."
else
  say "Done."
fi
say "Undo with: $source_dir/uninstall.sh"
