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

remove_block() {
  local file=$1 tmp
  has_block "$file" || return 0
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
  [[ -f $STATE_FILE ]] && grep -v "^$1=" "$STATE_FILE" >"$tmp"
  printf '%s=%s\n' "$1" "$2" >>"$tmp"
  mv "$tmp" "$STATE_FILE"
}

# The bar is changed through Omarchy's own commands, which talk to the running
# shell, so they only work inside a graphical session.
shell_running() { command -v omarchy-shell &>/dev/null && omarchy-shell shell rescanPlugins &>/dev/null; }

on_bar() {
  command -v omarchy-plugin-list &>/dev/null || return 1
  omarchy-plugin-list --json 2>/dev/null | jq -e --arg id "$1" 'any(.[]; .id == $id and (.enabled // false))' >/dev/null
}
