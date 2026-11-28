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

# ---- Bar ------------------------------------------------------------------------

link="$PLUGINS_DIR/$PLUGIN_ID"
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
    on_bar "$PLUGIN_ID" && omarchy-plugin-disable "$PLUGIN_ID" >/dev/null
    state_set agents_replaced 0
  else
    warn "the Omarchy shell isn't running, so the bar was not changed. In your desktop session, run:"
    warn "  omarchy plugin disable $PLUGIN_ID && omarchy bar put $AGENTS_WIDGET"
  fi
  [[ -L $link ]] && rm -f "$link"
  say "Removed the Felan panel"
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
    say "Removed Felan for Omarchy's lines from $file"
  fi
done

for name in "${OVERRIDES[@]}"; do
  target="$USER_BIN/$name"
  # Only links into this project; a file of the user's own stays.
  if [[ -L $target && $(readlink "$target") == */bin/$name ]] && grep -qF "Felan for Omarchy" "$target" 2>/dev/null; then
    rm -f "$target"
  fi
  backup=$(state_get "backup_$name")
  if [[ -n $backup && -f $backup && ! -e $target ]]; then
    mv "$backup" "$target"
    say "Restored your earlier $target"
  fi
done
rmdir "$USER_BIN" 2>/dev/null || true

if grep -qsF "omarchy-user/bin" "$UWSM_ENV" "$HYPR_CONFIG" "$BASHRC"; then
  say "Your own PATH lines for $USER_BIN were left in place."
fi

rm -f "$STATE_FILE"
say ""
say "Done. Felan is still installed; remove it with: npm uninstall --global @felan-ai/felan"
