# Shared by install.sh and uninstall.sh. Sourced, not executed.
# shellcheck shell=bash disable=SC2034 # The settings below are read by the scripts that source this.

PLUGIN_ID="felan.bar"
AGENTS_WIDGET="omarchy.agents"
USER_BIN="$HOME/.local/share/omarchy-user/bin"
PLUGINS_DIR="$HOME/.config/omarchy/plugins"
AGENT_FILE="$HOME/.config/omarchy/defaults/agent"
MENU_FILE="$HOME/.config/omarchy/extensions/omarchy-menu.jsonc"
UWSM_ENV="$HOME/.config/uwsm/env"
HYPR_CONFIG="$HOME/.config/hypr/hyprland.lua"
BASHRC="$HOME/.bashrc"
STATE_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/felan-omarchy/state"
OVERRIDES=(omarchy-agent omarchy-default-agent)

# Every block this project adds to a user file sits between these markers,
# behind the file's own comment prefix, so uninstall removes exactly them.
BLOCK_BEGIN=">>> felan-omarchy >>>"
BLOCK_END="<<< felan-omarchy <<<"

say() { printf '%s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

has_block() { [[ -f $1 ]] && grep -qF "$BLOCK_BEGIN" "$1"; }

# Removes the block only when its end marker follows its begin marker: with
# the end edited away, the rest of the file would go with it.
remove_block() {
  local file=$1 tmp begin end
  has_block "$file" || return 0
  begin=$(grep -nF "$BLOCK_BEGIN" "$file" | head -n 1 | cut -d: -f1 || true)
  end=$(grep -nF "$BLOCK_END" "$file" | tail -n 1 | cut -d: -f1 || true)
  if [[ -z $end || $end -lt $begin ]]; then
    warn "$file has a '$BLOCK_BEGIN' line without its '$BLOCK_END'; remove the Felan lines from it by hand"
    return 0
  fi
  tmp=$(mktemp)
  awk -v begin="$BLOCK_BEGIN" -v end="$BLOCK_END" '
    index($0, begin) { skip = 1; next }
    skip && index($0, end) { skip = 0; next }
    !skip
  ' "$file" >"$tmp"
  cat "$tmp" >"$file"
  rm -f "$tmp"
}

# insert_block <file> <after-regex|""> <block-text>
# Inserts after the first line matching the regex, or at the end without one.
insert_block() {
  local file=$1 after=$2 block=$3 tmp
  tmp=$(mktemp)
  if [[ -n $after ]] && grep -qE "$after" "$file"; then
    # Through the environment, since awk -v would unescape the block's backslashes.
    PATTERN=$after BLOCK=$block awk '
      { print }
      !done && $0 ~ ENVIRON["PATTERN"] { print ENVIRON["BLOCK"]; done = 1 }
    ' "$file" >"$tmp"
  else
    cat "$file" >"$tmp"
    printf '%s\n' "$block" >>"$tmp"
  fi
  cat "$tmp" >"$file"
  rm -f "$tmp"
}

state_get() {
  [[ -f $STATE_FILE ]] || return 0
  sed -n "s/^$1=//p" "$STATE_FILE" | tail -n 1
}

state_set() {
  local tmp
  mkdir -p "$(dirname "$STATE_FILE")"
  tmp=$(mktemp)
  if [[ -f $STATE_FILE ]]; then
    grep -v "^$1=" "$STATE_FILE" >"$tmp" || true
  fi
  printf '%s=%s\n' "$1" "$2" >>"$tmp"
  mv "$tmp" "$STATE_FILE"
}

# One of this project's override links, from any checkout of it.
ours() { [[ -L $1 ]] && grep -qF "Felan for Omarchy" "$1" 2>/dev/null; }

# Whether a file sets something up outside comments.
mentions() { [[ -f $1 ]] && grep -v -E '^[[:space:]]*(#|--)' "$1" | grep -qF "$2"; }

# The menu file as Omarchy's reader sees it: whole-line // comments and
# trailing commas dropped, then JSON.
menu_json() {
  sed -E '/^[[:space:]]*\/\//d' "$1" | tr '\n' ' ' | sed -E 's/,([[:space:]]*[]}])/\1/g'
}

# The bar is changed through Omarchy's own commands, which talk to the running
# shell, so they only work inside a graphical session.
shell_running() { command -v omarchy-shell &>/dev/null && omarchy-shell shell rescanPlugins &>/dev/null; }

on_bar() {
  command -v omarchy-plugin-list &>/dev/null || return 1
  omarchy-plugin-list --json 2>/dev/null | jq -e --arg id "$1" 'any(.[]; .id == $id and (.enabled // false))' >/dev/null
}
