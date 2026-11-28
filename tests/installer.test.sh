#!/bin/bash

# Runs install.sh and uninstall.sh against a throwaway HOME with stand-ins for
# Omarchy's commands, and checks what they leave behind.

set -euo pipefail

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
failures=0

check() {
  local description=$1
  shift
  if "$@"; then
    printf 'ok   %s\n' "$description"
  else
    printf 'FAIL %s\n' "$description"
    failures=$((failures + 1))
  fi
}

count() { grep -cF -- "$2" "$1" 2>/dev/null || true; }

setup() {
  sandbox=$(mktemp -d)
  export HOME="$sandbox/home"
  export XDG_STATE_HOME="$HOME/.local/state"
  export OMARCHY_PATH="$sandbox/omarchy"
  stubs="$sandbox/stubs"
  log="$sandbox/calls.log"
  bar="$sandbox/bar.json"
  mkdir -p "$HOME/.config/hypr" "$OMARCHY_PATH/bin" "$OMARCHY_PATH/config/omarchy/extensions" "$stubs"
  : >"$log"

  # Omarchy's own commands, which the overrides hand other agents to.
  printf '#!/bin/bash\necho "stock omarchy-agent $*"\n' >"$OMARCHY_PATH/bin/omarchy-agent"
  # Like Omarchy's: with no argument it prints the saved default.
  cat >"$OMARCHY_PATH/bin/omarchy-default-agent" <<'EOF'
#!/bin/bash
if (($# == 0)); then cat "$HOME/.config/omarchy/defaults/agent" 2>/dev/null; exit 0; fi
echo "stock omarchy-default-agent $*"
EOF
  printf '{\n  // Omarchy menu extensions\n}\n' >"$OMARCHY_PATH/config/omarchy/extensions/omarchy-menu.jsonc"

  printf '# bashrc\n[[ -r /usr/share/omarchy/default/bash/env-bootstrap ]] && source /usr/share/omarchy/default/bash/env-bootstrap\n[[ $- != *i* ]] && return\nalias ll="ls -l"\n' >"$HOME/.bashrc"
  printf 'require("hypr.bindings")\n' >"$HOME/.config/hypr/hyprland.lua"
  cp "$HOME/.bashrc" "$sandbox/bashrc.orig"
  cp "$HOME/.config/hypr/hyprland.lua" "$sandbox/hyprland.orig"
  printf 'claude\n' >"$sandbox/agent.orig"
  mkdir -p "$HOME/.config/omarchy/defaults"
  cp "$sandbox/agent.orig" "$HOME/.config/omarchy/defaults/agent"

  # The running shell: a bar with the Agents panel on it.
  printf '["omarchy.clock","omarchy.agents"]\n' >"$bar"
  cat >"$stubs/omarchy-shell" <<EOF
#!/bin/bash
echo "omarchy-shell \$*" >>"$log"
EOF
  cat >"$stubs/omarchy-plugin-list" <<EOF
#!/bin/bash
jq '[.[] | {id: ., enabled: true}]' "$bar"
EOF
  cat >"$stubs/omarchy-bar" <<EOF
#!/bin/bash
echo "omarchy-bar \$*" >>"$log"
id=\$2
if [[ \${3:-} == --before ]]; then
  jq --arg id "\$id" --arg ref "\$4" 'if index(\$id) then . else (index(\$ref)) as \$i | .[:\$i] + [\$id] + .[\$i:] end' "$bar" >"$bar.tmp"
else
  jq --arg id "\$id" 'if index(\$id) then . else . + [\$id] end' "$bar" >"$bar.tmp"
fi
mv "$bar.tmp" "$bar"
EOF
  cat >"$stubs/omarchy-plugin-disable" <<EOF
#!/bin/bash
echo "omarchy-plugin-disable \$*" >>"$log"
jq --arg id "\$1" 'map(select(. != \$id))' "$bar" >"$bar.tmp" && mv "$bar.tmp" "$bar"
EOF
  printf '#!/bin/bash\necho "felan $*"\n' >"$stubs/felan"
  printf '#!/bin/bash\necho "launch-tui $*"\n' >"$stubs/omarchy-launch-tui"
  chmod +x "$stubs"/* "$OMARCHY_PATH"/bin/*
  export PATH="$HOME/.local/share/omarchy-user/bin:$stubs:$PATH"
}

bar_is() { [[ $(jq -c . "$bar") == "$1" ]]; }

# ---- Install, replacing the Agents panel -----------------------------------------
setup
bash "$repo/install.sh" --yes --bar replace >/dev/null

user_bin="$HOME/.local/share/omarchy-user/bin"
check "links omarchy-agent" test -L "$user_bin/omarchy-agent"
check "links omarchy-default-agent" test -L "$user_bin/omarchy-default-agent"
check "adds the uwsm PATH block" test "$(count "$HOME/.config/uwsm/env" ">>> felan-omarchy >>>")" = 1
check "adds the Hyprland PATH block" test "$(count "$HOME/.config/hypr/hyprland.lua" ">>> felan-omarchy >>>")" = 1
check "adds the Bash PATH block" test "$(count "$HOME/.bashrc" ">>> felan-omarchy >>>")" = 1
check "puts the Bash block before the non-interactive return" \
  test "$(grep -n "felan-omarchy >>>" "$HOME/.bashrc" | cut -d: -f1)" -lt "$(grep -n 'return$' "$HOME/.bashrc" | cut -d: -f1)"
check "adds the menu entry" test "$(count "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc" '"setup.default.agent.felan"')" = 1
check "menu file still parses as Omarchy reads it" bash -c "
  sed -E '/^[[:space:]]*\/\//d' '$HOME/.config/omarchy/extensions/omarchy-menu.jsonc' | tr '\n' ' ' | sed -E 's/,([[:space:]]*[]}])/\1/g' | jq -e '.\"setup.default.agent.felan\".label == \"Felan\"' >/dev/null"
check "makes Felan the default agent" test "$(cat "$HOME/.config/omarchy/defaults/agent")" = felan
check "replaces the Agents panel in place" bar_is '["omarchy.clock","felan.bar"]'
check "links the plugin" test -L "$HOME/.config/omarchy/plugins/felan.bar"

# ---- Again: nothing doubles -------------------------------------------------------
bash "$repo/install.sh" --yes --bar replace >/dev/null
check "second run adds no second Bash block" test "$(count "$HOME/.bashrc" ">>> felan-omarchy >>>")" = 1
check "second run adds no second menu entry" test "$(count "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc" '"setup.default.agent.felan"')" = 1
check "second run keeps the original previous agent" grep -qx "previous_agent=claude" "$XDG_STATE_HOME/felan-omarchy/state"

# ---- The overrides ------------------------------------------------------------------
check "launches Felan in a terminal" test "$(omarchy-agent)" = "launch-tui --app-id=org.omarchy.agent felan"
check "passes a prompt after --" test "$(omarchy-agent --inline --prompt "-v please")" = "felan -- -v please"
check "reads the default through Omarchy" test "$(omarchy-default-agent)" = felan
check "hands other agents to Omarchy" test "$(omarchy-default-agent codex)" = "stock omarchy-default-agent codex"
printf 'codex\n' >"$HOME/.config/omarchy/defaults/agent"
check "launches other defaults through Omarchy" test "$(omarchy-agent --pick)" = "stock omarchy-agent --pick"
check "choosing Felan saves it and launches it" test "$(omarchy-default-agent felan)" = "launch-tui --app-id=org.omarchy.agent felan"
check "choosing Felan saved it" test "$(cat "$HOME/.config/omarchy/defaults/agent")" = felan

# ---- Uninstall ------------------------------------------------------------------------
bash "$repo/uninstall.sh" >/dev/null
check "restores .bashrc" cmp -s "$HOME/.bashrc" "$sandbox/bashrc.orig"
check "restores hyprland.lua" cmp -s "$HOME/.config/hypr/hyprland.lua" "$sandbox/hyprland.orig"
check "removes the menu entry" test "$(count "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc" "felan")" = 0
check "restores the previous default agent" cmp -s "$HOME/.config/omarchy/defaults/agent" "$sandbox/agent.orig"
check "puts the Agents panel back in place" bar_is '["omarchy.clock","omarchy.agents"]'
check "removes the overrides" test ! -e "$user_bin/omarchy-agent"
check "removes the plugin link" test ! -e "$HOME/.config/omarchy/plugins/felan.bar"
rm -rf "$sandbox"

# ---- A user's own override, and no running shell ---------------------------------------
setup
mkdir -p "$HOME/.local/share/omarchy-user/bin"
printf '#!/bin/bash\necho mine\n' >"$HOME/.local/share/omarchy-user/bin/omarchy-agent"
chmod +x "$HOME/.local/share/omarchy-user/bin/omarchy-agent"
printf '#!/bin/bash\nexit 1\n' >"$stubs/omarchy-shell"
output=$(bash "$repo/install.sh" --yes --bar add 2>&1)
check "keeps the user's override aside" bash -c "ls '$HOME/.local/share/omarchy-user/bin/' | grep -q 'omarchy-agent.bak'"
check "says how to change the bar later" grep -qF "omarchy bar put felan.bar" <<<"$output"
check "leaves the bar alone without a shell" bar_is '["omarchy.clock","omarchy.agents"]'
bash "$repo/uninstall.sh" >/dev/null 2>&1
check "puts the user's override back" test "$("$HOME/.local/share/omarchy-user/bin/omarchy-agent")" = mine
rm -rf "$sandbox"

((failures == 0)) || {
  echo "$failures check(s) failed"
  exit 1
}
echo "all checks passed"
