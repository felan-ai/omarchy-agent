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
HYPR_BINDINGS="$HOME/.config/hypr/bindings.lua"
BASHRC="$HOME/.bashrc"
STATE_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/felan-omarchy/state"
OVERRIDES=(omarchy-agent omarchy-default-agent)

# General installer blocks sit between these markers,
# behind the file's own comment prefix, so uninstall removes exactly them.
BLOCK_BEGIN=">>> felan-omarchy >>>"
BLOCK_END="<<< felan-omarchy <<<"
VOICE_KEY_BEGIN="-- >>> felan-omarchy voice-key >>>"
VOICE_KEY_END="-- <<< felan-omarchy voice-key <<<"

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

# Render only allowlisted IDs; never interpolate an arbitrary CLI argument into Lua.
voice_key_block() {
  local key
  case "${1:-}" in
  off) return 0 ;;
  right-option)
    cat <<EOF
$VOICE_KEY_BEGIN
-- Replace only the dictation hold pair; leave Alt + Space alone.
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
end
$VOICE_KEY_END
EOF
    return 0
    ;;
  F[1-9] | F1[0-2]) key=$1 ;;
  Ctrl+Alt+V) key="CTRL + ALT + V" ;;
  Ctrl+Shift+Space) key="CTRL + SHIFT + SPACE" ;;
  Super+Shift+V) key="SUPER + SHIFT + V" ;;
  *) return 1 ;;
  esac
  printf '%s\n' "$VOICE_KEY_BEGIN" \
    "o.bind_hold(\"$key\", \"Start Felan Voice\", \"omarchy-shell felan.bar voiceDown\", \"Release Felan Voice\", \"omarchy-shell felan.bar voiceUp\")" \
    "$VOICE_KEY_END"
}

# Byte offsets preserve personal lines, including a suffix without a final newline.
# Refuse damaged markers or edited bodies instead of guessing what we own.
voice_key_range() {
  local -x LC_ALL=C
  local range begin end mode current
  range=$(awk -v begin="$VOICE_KEY_BEGIN" -v end="$VOICE_KEY_END" '
    index($0, begin) { starts++; first = bytes + 0; if ($0 != begin) bad = 1 }
    index($0, end) { ends++; last = bytes + length($0) + 1; if ($0 != end) bad = 1 }
    { bytes += length($0) + 1 }
    END {
      if (!starts && !ends) print "none"
      else if (bad || starts != 1 || ends != 1 || last <= first) exit 1
      else print first, last
    }
  ' "$HYPR_BINDINGS") || return 1
  if [[ $range == none ]]; then
    say none
    return 0
  fi
  read -r begin end <<<"$range"
  # Read through the end marker, excluding its optional newline. Reject NULs
  # or a short read rather than matching a truncated shell string.
  current=$(head -c "$((end - 1))" "$HYPR_BINDINGS" | tail -c "+$((begin + 1))") || return 1
  ((${#current} == end - begin - 1)) || return 1
  for mode in right-option F{1..12} Ctrl+Alt+V Ctrl+Shift+Space Super+Shift+V; do
    if [[ $current == "$(voice_key_block "$mode")" ]]; then
      say "$range $mode"
      return 0
    fi
  done
  return 1
}

# Change only the managed binding and its rollback metadata.
# No installation, shell IPC, reload or other desktop changes happen here.
set_voice_key() {
  local mode=${1:-} range=none begin end previous size tmp block
  if [[ $# != 1 ]] || ! block=$(voice_key_block "$mode"); then
    warn "voice key must be right-option, off, F1–F12, Ctrl+Alt+V, Ctrl+Shift+Space or Super+Shift+V"
    return 1
  fi
  if [[ -e $HYPR_BINDINGS || -L $HYPR_BINDINGS ]]; then
    [[ -f $HYPR_BINDINGS ]] || { warn "$HYPR_BINDINGS is not a regular file"; return 1; }
    range=$(voice_key_range) || {
      warn "$HYPR_BINDINGS has a damaged Felan Voice block; repair it before retrying"
      return 1
    }
  fi

  if [[ $range == none ]]; then
    [[ $mode != off ]] || return 0
    mkdir -p "$(dirname "$HYPR_BINDINGS")"
    if [[ -f $HYPR_BINDINGS ]]; then
      state_set voice_key_created 0
    else
      state_set voice_key_created 1
      touch "$HYPR_BINDINGS"
    fi
    state_set voice_key_added_newline 0
    if [[ -s $HYPR_BINDINGS && -n $(tail -c 1 "$HYPR_BINDINGS") ]]; then
      state_set voice_key_added_newline 1
      printf '\n' >>"$HYPR_BINDINGS"
    fi
    printf '%s\n' "$block" >>"$HYPR_BINDINGS"
  else
    read -r begin end previous <<<"$range"
    if [[ $previous == "$mode" ]]; then
      if [[ $mode == right-option ]]; then
        say "Felan Voice's Right Option override is already set"
      else
        say "Felan Voice's $mode shortcut is already set"
      fi
      return 0
    fi
    size=$(wc -c <"$HYPR_BINDINGS")
    ((end <= size)) || end=$size
    # Undo our separator only at EOF; retain it if personal lines now follow.
    if [[ $mode == off && $(state_get voice_key_added_newline) == 1 ]] && ((end == size && begin > 0)); then
      begin=$((begin - 1))
    fi
    tmp=$(mktemp)
    head -c "$begin" "$HYPR_BINDINGS" >"$tmp"
    if [[ $mode != off ]]; then printf '%s\n' "$block" >>"$tmp"; fi
    tail -c "+$((end + 1))" "$HYPR_BINDINGS" >>"$tmp"
    cat "$tmp" >"$HYPR_BINDINGS"
    rm -f "$tmp"
  fi
  if [[ $mode == right-option ]]; then
    say "Bound Right Option to Felan Voice instead of Omarchy dictation; Alt + Space is unchanged"
    return 0
  elif [[ $mode != off ]]; then
    say "Bound $mode to Felan Voice; Omarchy's dictation bindings are unchanged"
    return 0
  fi

  if [[ $(state_get voice_key_created) == 1 && ! -s $HYPR_BINDINGS && ! -L $HYPR_BINDINGS ]]; then
    rm -f "$HYPR_BINDINGS"
  fi
  if [[ -f $STATE_FILE ]]; then
    state_set voice_key_created 0
    state_set voice_key_added_newline 0
  fi
  say "Removed Felan Voice's managed shortcut; Omarchy's bindings apply again"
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
