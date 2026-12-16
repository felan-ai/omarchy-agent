#!/bin/bash

# Felan for Omarchy: undoes install.sh. Felan itself stays installed.

set -euo pipefail

source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
source "$source_dir/lib/common.sh"

if [[ ${1:-} == "-h" || ${1:-} == "--help" ]]; then
  echo "Usage: uninstall.sh"
  exit 0
fi

# Restore the stock dictation hold pair before removing the Felan panel.
# A damaged managed block stops uninstall rather than losing its recovery state.
set_voice_key off

# ---- Bar ------------------------------------------------------------------------
# Changed through the running shell. Without one, the link and what install
# recorded stay, so running this again in the desktop session finishes it.

link="$PLUGINS_DIR/$PLUGIN_ID"
bar_pending=false
if [[ -L $link || $(state_get agents_replaced) == 1 ]]; then
  if shell_running; then
    if [[ $(state_get agents_replaced) == 1 ]] && ! on_bar "$AGENTS_WIDGET"; then
      # Back where the Felan panel was, which is where Agents was before.
      if on_bar "$PLUGIN_ID"; then
        omarchy-bar put "$AGENTS_WIDGET" --before "$PLUGIN_ID" >/dev/null
      else
        omarchy-bar put "$AGENTS_WIDGET" >/dev/null
      fi
      say "Put the Agents panel back in the bar"
    fi
    if on_bar "$PLUGIN_ID"; then omarchy-plugin-disable "$PLUGIN_ID" >/dev/null; fi
    state_set agents_replaced 0
    if [[ -L $link ]]; then rm -f "$link"; fi
    say "Removed the Felan panel"
  else
    bar_pending=true
    hint="omarchy plugin disable $PLUGIN_ID"
    [[ $(state_get agents_replaced) == 1 ]] && hint="omarchy bar put $AGENTS_WIDGET --before $PLUGIN_ID && $hint"
    warn "the Omarchy shell isn't running, so the bar was not changed. Run this again in your desktop session, or:"
    warn "  $hint"
  fi
fi

# ---- Default agent --------------------------------------------------------------
# Omarchy's launcher can't start Felan once the overrides are gone, so a Felan
# default goes back to what it was before, or to no default.

if [[ $(cat "$AGENT_FILE" 2>/dev/null || true) == "felan" ]]; then
  previous=$(state_get previous_agent)
  if [[ -n $previous ]]; then
    printf '%s\n' "$previous" >"$AGENT_FILE"
    say "Default agent is $previous again"
  else
    rm -f "$AGENT_FILE"
    say "Removed Felan as the default agent; choose one under Setup > Default Agent"
  fi
fi

# ---- Menu, PATH and overrides ----------------------------------------------------

for file in "$MENU_FILE" "$UWSM_ENV" "$HYPR_CONFIG" "$BASHRC"; do
  if has_block "$file"; then
    remove_block "$file"
    has_block "$file" || say "Removed Felan for Omarchy's lines from $file"
  fi
done

# A menu file install copied in only to add Felan goes again once it is back
# to Omarchy's template.
template="${OMARCHY_PATH:-/usr/share/omarchy}/config/omarchy/extensions/omarchy-menu.jsonc"
if [[ $(state_get menu_created) == 1 && -f $template ]] && cmp -s "$MENU_FILE" "$template"; then
  rm -f "$MENU_FILE"
fi

for name in "${OVERRIDES[@]}"; do
  target="$USER_BIN/$name"
  # Only links of this project's; a file of the user's own stays.
  if ours "$target"; then rm -f "$target"; fi
  backup=$(state_get "backup_$name")
  if [[ -n $backup && ( -e $backup || -L $backup ) && ! -e $target && ! -L $target ]]; then
    mv "$backup" "$target"
    say "Restored your earlier $target"
  fi
done
rmdir "$USER_BIN" 2>/dev/null || true

if mentions "$UWSM_ENV" "omarchy-user/bin" || mentions "$HYPR_CONFIG" "omarchy-user/bin" || mentions "$BASHRC" "omarchy-user/bin"; then
  say "Your own PATH lines for $USER_BIN were left in place."
fi

if [[ $bar_pending == false ]]; then rm -f "$STATE_FILE"; fi
say ""
say "Done. Felan is still installed; remove it with: npm uninstall --global @felan-ai/felan"
