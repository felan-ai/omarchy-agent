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

count() {
  if [[ -f $1 ]]; then grep -cF -- "$2" "$1" || true; else echo 0; fi
}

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
  cat >"$HOME/.config/hypr/bindings.lua" <<'EOF'
-- Personal shortcuts, including the independent dictation toggle.
o.bind("ALT + SPACE", "Toggle dictation", "omarchy-dictation toggle")
o.bind("SUPER + F12", "Personal shortcut", "personal-command")
EOF
  cp "$HOME/.bashrc" "$sandbox/bashrc.orig"
  cp "$HOME/.config/hypr/hyprland.lua" "$sandbox/hyprland.orig"
  cp "$HOME/.config/hypr/bindings.lua" "$sandbox/bindings.orig"
  printf 'claude\n' >"$sandbox/agent.orig"
  mkdir -p "$HOME/.config/omarchy/defaults"
  cp "$sandbox/agent.orig" "$HOME/.config/omarchy/defaults/agent"

  # The running shell: a bar with the Agents panel on it.
  printf '["omarchy.clock","omarchy.agents"]\n' >"$bar"
  cat >"$stubs/omarchy-shell" <<EOF
#!/bin/bash
echo "omarchy-shell \$*" >>"$log"
EOF
  cat >"$stubs/hyprctl" <<EOF
#!/bin/bash
echo "hyprctl \$*" >>"$log"
exit 1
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
voice_key_rejected() { ! bash "$repo/voice-key.sh" "$@" >/dev/null 2>&1; }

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
check "default install leaves keyboard bindings untouched" cmp -s "$HOME/.config/hypr/bindings.lua" "$sandbox/bindings.orig"

# ---- Again: nothing doubles -------------------------------------------------------
output=$(bash "$repo/install.sh" --yes --bar replace 2>&1)
check "second run adds no second Bash block" test "$(count "$HOME/.bashrc" ">>> felan-omarchy >>>")" = 1
check "second run adds no second menu entry" test "$(count "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc" '"setup.default.agent.felan"')" = 1
check "second run keeps the original previous agent" grep -qx "previous_agent=claude" "$XDG_STATE_HOME/felan-omarchy/state"
check "second run leaves the panel where it is" test "$(grep -c "omarchy-bar put felan.bar" "$log")" = 1
check "second run says PATH is already set" grep -qF "is already on PATH" <<<"$output"
no_relogin() { ! grep -qF "Log out" <<<"$output"; }
check "and does not ask to log in again" no_relogin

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
check "default uninstall leaves keyboard bindings untouched" cmp -s "$HOME/.config/hypr/bindings.lua" "$sandbox/bindings.orig"
check "removes the menu file it created from the template" test ! -e "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc"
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

# ---- Re-run after choosing another default -----------------------------------------------
# The state file then holds only the key being replaced.
setup
bash "$repo/install.sh" --yes --bar skip >/dev/null
printf 'codex\n' >"$HOME/.config/omarchy/defaults/agent"
bash "$repo/install.sh" --yes --bar skip >/dev/null
check "a re-run makes Felan the default again" test "$(cat "$HOME/.config/omarchy/defaults/agent")" = felan
check "and remembers the newer previous default" grep -qx "previous_agent=codex" "$XDG_STATE_HOME/felan-omarchy/state"
rm -rf "$sandbox"

# ---- Uninstall with only the bar recorded ---------------------------------------------------
setup
bash "$repo/install.sh" --yes --no-default --bar replace >/dev/null
bash "$repo/uninstall.sh" >/dev/null
check "uninstall runs to the end" test ! -e "$HOME/.local/share/omarchy-user/bin/omarchy-agent"
check "and puts Agents back" bar_is '["omarchy.clock","omarchy.agents"]'
check "and leaves the default alone" cmp -s "$HOME/.config/omarchy/defaults/agent" "$sandbox/agent.orig"
rm -rf "$sandbox"

# ---- Uninstall without the shell, then with it ---------------------------------------------
setup
bash "$repo/install.sh" --yes --bar replace >/dev/null
mv "$stubs/omarchy-shell" "$stubs/omarchy-shell.off"
printf '#!/bin/bash\nexit 1\n' >"$stubs/omarchy-shell"
chmod +x "$stubs/omarchy-shell"
bash "$repo/uninstall.sh" >/dev/null 2>&1
check "without the shell the plugin link stays" test -L "$HOME/.config/omarchy/plugins/felan.bar"
check "and so does what install recorded" grep -qx "agents_replaced=1" "$XDG_STATE_HOME/felan-omarchy/state"
mv "$stubs/omarchy-shell.off" "$stubs/omarchy-shell"
bash "$repo/uninstall.sh" >/dev/null
check "a second run in the session puts Agents back" bar_is '["omarchy.clock","omarchy.agents"]'
check "and removes the link" test ! -e "$HOME/.config/omarchy/plugins/felan.bar"
rm -rf "$sandbox"

# ---- A block whose end marker was edited away ------------------------------------------------
setup
bash "$repo/install.sh" --yes --bar skip >/dev/null
sed -i '/<<< felan-omarchy <<</d' "$HOME/.bashrc"
cp "$HOME/.bashrc" "$sandbox/bashrc.edited"
output=$(bash "$repo/uninstall.sh" 2>&1)
check "a broken block is left as it is" cmp -s "$HOME/.bashrc" "$sandbox/bashrc.edited"
check "with a warning" grep -qF "without its" <<<"$output"
rm -rf "$sandbox"

# ---- Menu files laid out differently ---------------------------------------------------------
for layout in '{ "personal": {"label":"Personal"} }' $'{\n  "items": {\n    "personal": {"label":"Personal"}\n  }\n}'; do
  setup
  mkdir -p "$HOME/.config/omarchy/extensions"
  printf '%s\n' "$layout" >"$HOME/.config/omarchy/extensions/omarchy-menu.jsonc"
  cp "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc" "$sandbox/menu.orig"
  output=$(bash "$repo/install.sh" --yes --bar skip 2>&1)
  check "a menu laid out otherwise is not edited" cmp -s "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc" "$sandbox/menu.orig"
  check "and the line to add is shown" grep -qF '"setup.default.agent.felan":' <<<"$output"
  rm -rf "$sandbox"
done

# ---- A user's own link in the bin directory ---------------------------------------------------
setup
mkdir -p "$HOME/.local/share/omarchy-user/bin" "$sandbox/mine"
printf '#!/bin/bash\necho my-link\n' >"$sandbox/mine/omarchy-default-agent"
chmod +x "$sandbox/mine/omarchy-default-agent"
ln -s "$sandbox/mine/omarchy-default-agent" "$HOME/.local/share/omarchy-user/bin/omarchy-default-agent"
bash "$repo/install.sh" --yes --bar skip >/dev/null 2>&1
check "a user's own link is kept aside" bash -c "ls '$HOME/.local/share/omarchy-user/bin/' | grep -q 'omarchy-default-agent.bak'"
bash "$repo/uninstall.sh" >/dev/null 2>&1
check "and put back" test "$(readlink "$HOME/.local/share/omarchy-user/bin/omarchy-default-agent")" = "$sandbox/mine/omarchy-default-agent"
rm -rf "$sandbox"

# ---- Piped from curl, run in a directory that looks like a checkout -----------------------------
setup
cat >"$stubs/git" <<EOF
#!/bin/bash
echo "git \$*" >>"$log"
if [[ \$1 == clone ]]; then mkdir -p "\$(dirname "\${*: -1}")" && cp -r "$repo" "\${*: -1}"; fi
EOF
chmod +x "$stubs/git"
mkdir -p "$sandbox/decoy/lib" "$sandbox/decoy/plugin"
printf 'echo DECOY\nexit 9\n' >"$sandbox/decoy/lib/common.sh"
printf '{}\n' >"$sandbox/decoy/plugin/manifest.json"
output=$(cd "$sandbox/decoy" && bash -s -- --yes --bar skip <"$repo/install.sh" 2>&1)
no_decoy() { ! grep -q DECOY <<<"$output"; }
check "a piped install never runs the current directory's files" no_decoy
check "it clones the managed checkout" grep -qF "git clone" "$log"
check "and links from there" test "$(readlink "$HOME/.local/share/omarchy-user/bin/omarchy-agent")" = "$HOME/.local/share/felan-omarchy/bin/omarchy-agent"
rm -rf "$sandbox"

# A panel installation failure must not displace the working dictation keys.
setup
mkdir -p "$HOME/.config/omarchy/plugins/felan.bar"
install_fails() { ! bash "$repo/install.sh" --yes --bar add --voice-key right-option >/dev/null 2>&1; }
check "panel installation refuses an unrelated directory" install_fails
check "failed install preserves dictation" cmp -s "$HOME/.config/hypr/bindings.lua" "$sandbox/bindings.orig"
rm -rf "$sandbox"

# ---- Explicit Right Option opt-in, idempotence, disable and uninstall --------------------------
setup
bindings="$HOME/.config/hypr/bindings.lua"
bash "$repo/install.sh" --yes --bar skip --voice-key right-option >/dev/null
check "voice opt-in adds one managed block" test "$(count "$bindings" '-- >>> felan-omarchy voice-key >>>')" = 1
cat "$sandbox/bindings.orig" >"$sandbox/bindings.expected"
cat >>"$sandbox/bindings.expected" <<'EOF'
-- >>> felan-omarchy voice-key >>>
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
-- <<< felan-omarchy voice-key <<<
EOF
check "Right Option block remains byte-compatible with the original writer" cmp -s "$bindings" "$sandbox/bindings.expected"
cp "$bindings" "$sandbox/bindings.enabled"
bash "$repo/install.sh" --yes --bar skip --voice-key right-option >/dev/null
check "voice opt-in is byte-for-byte idempotent" cmp -s "$bindings" "$sandbox/bindings.enabled"
bash "$repo/install.sh" --yes --bar skip >/dev/null
check "omitting voice-key preserves an existing opt-in" cmp -s "$bindings" "$sandbox/bindings.enabled"

# Execute the generated Lua for plain US, AltGr-first and US-first mixed layouts.
# These cases model keyboard.altgr(), just as stock dictation.lua uses it.
cat >"$sandbox/check-voice.lua" <<'EOF'
local altgr = arg[1] ~= "us"
local unbound, holds, personal = {}, {}, {}
package.preload["default.hypr.keyboard"] = function()
  return { altgr = function() return altgr end }
end
hl = { unbind = function(key) table.insert(unbound, key) end }
o = {
  bind = function(key, _, command) personal[key] = command end,
  bind_hold = function(key, _, press, _, release, options)
    assert(unbound[#unbound] == key, "unbind the stock press/release pair first")
    assert(press == "omarchy-shell felan.bar voiceDown")
    assert(release == "omarchy-shell felan.bar voiceUp")
    assert(options.ignore_mods == true, "modifier masks change on release")
    assert(options.release == nil, "bind_hold must construct its own release half")
    if altgr then
      assert(options.long_press == true and options.non_consuming == true,
        "AltGr chords must type normally and cancel recording")
    else
      assert(options.long_press == nil and options.non_consuming == nil)
    end
    table.insert(holds, key)
  end,
}
dofile(arg[2])
assert(#holds == (altgr and 2 or 1) and #unbound == #holds)
assert(holds[1] == "ALT + Alt_R")
if altgr then assert(holds[2] == "ISO_Level3_Shift") end
assert(personal["ALT + SPACE"] == "omarchy-dictation toggle", "Alt+Space stays intact")
assert(personal["SUPER + F12"] == "personal-command", "personal shortcuts stay intact")
assert(personal.F8 == nil, "no F8 fallback")
EOF
for layout in us de us,de; do
  check "voice Lua preserves hold and AltGr safeguards for $layout" lua "$sandbox/check-voice.lua" "$layout" "$bindings"
done

bash "$repo/install.sh" --yes --bar skip --voice-key off >/dev/null
check "voice-key off restores personal bindings exactly" cmp -s "$bindings" "$sandbox/bindings.orig"
bash "$repo/install.sh" --yes --bar skip --voice-key off >/dev/null
check "voice-key off is idempotent" cmp -s "$bindings" "$sandbox/bindings.orig"
bash "$repo/install.sh" --yes --bar skip --voice-key right-option >/dev/null
printf '%s' '-- Personal edit made after opt-in' >>"$bindings"
cat "$sandbox/bindings.orig" >"$sandbox/bindings.edited"
printf '%s' '-- Personal edit made after opt-in' >>"$sandbox/bindings.edited"
bash "$repo/uninstall.sh" >/dev/null
check "uninstall removes voice binding while retaining personal edits without a final newline" cmp -s "$bindings" "$sandbox/bindings.edited"
check "voice uninstall removes rollback state" test ! -e "$XDG_STATE_HOME/felan-omarchy/state"
rm -rf "$sandbox"

# ---- Targeted changes do not install anything or call desktop commands ------------------------
setup
bindings="$HOME/.config/hypr/bindings.lua"
state="$XDG_STATE_HOME/felan-omarchy/state"
mkdir -p "$(dirname "$state")"
printf 'previous_agent=claude\nbackup_omarchy-agent=/a path/agent.bak\ncustom_state=leave me alone\n' >"$state"
cp "$state" "$sandbox/state.orig"
bash "$repo/voice-key.sh" right-option >/dev/null
cp "$bindings" "$sandbox/bindings.enabled"
cp "$state" "$sandbox/state.enabled"
output=$(bash "$repo/voice-key.sh" right-option)
check "targeted enable is idempotent" cmp -s "$bindings" "$sandbox/bindings.enabled"
check "Right Option keeps its existing already-set response" grep -qx "Felan Voice's Right Option override is already set" <<<"$output"

cat >"$sandbox/check-picker.lua" <<'EOF'
local holds, personal = 0, {}
hl = { unbind = function() error("new shortcuts must not unbind any key") end }
o = {
  bind = function(key, _, command) personal[key] = command end,
  bind_hold = function(...)
    assert(select("#", ...) == 5, "one hold pair, without Right Option options")
    local key, press_label, press, release_label, release = ...
    assert(key == arg[1])
    assert(press_label == "Start Felan Voice" and release_label == "Release Felan Voice")
    assert(press == "omarchy-shell felan.bar voiceDown")
    assert(release == "omarchy-shell felan.bar voiceUp")
    holds = holds + 1
  end,
}
dofile(arg[2])
assert(holds == 1, "exactly one hold pair")
assert(personal["ALT + SPACE"] == "omarchy-dictation toggle")
assert(personal["SUPER + F12"] == "personal-command")
EOF
for mode in F{1..12} Ctrl+Alt+V Ctrl+Shift+Space Super+Shift+V; do
  case "$mode" in
  Ctrl+Alt+V) expression="CTRL + ALT + V" ;;
  Ctrl+Shift+Space) expression="CTRL + SHIFT + SPACE" ;;
  Super+Shift+V) expression="SUPER + SHIFT + V" ;;
  *) expression=$mode ;;
  esac
  bash "$repo/voice-key.sh" "$mode" >/dev/null
  cat "$sandbox/bindings.orig" >"$sandbox/bindings.expected"
  printf '%s\n' '-- >>> felan-omarchy voice-key >>>' \
    "o.bind_hold(\"$expression\", \"Start Felan Voice\", \"omarchy-shell felan.bar voiceDown\", \"Release Felan Voice\", \"omarchy-shell felan.bar voiceUp\")" \
    '-- <<< felan-omarchy voice-key <<<' >>"$sandbox/bindings.expected"
  check "$mode replaces the previous choice with one canonical managed line" cmp -s "$bindings" "$sandbox/bindings.expected"
  check "$mode Lua adds exactly one hold pair without unbinding" lua "$sandbox/check-picker.lua" "$expression" "$bindings"
  bash "$repo/voice-key.sh" "$mode" >/dev/null
  check "$mode is byte-for-byte idempotent" cmp -s "$bindings" "$sandbox/bindings.expected"
  check "$mode preserves all rollback metadata" cmp -s "$state" "$sandbox/state.enabled"
done
bash "$repo/voice-key.sh" right-option >/dev/null
check "switching back restores the exact original Right Option block" cmp -s "$bindings" "$sandbox/bindings.enabled"
check "switching back to Right Option preserves rollback metadata" cmp -s "$state" "$sandbox/state.enabled"
bash "$repo/voice-key.sh" F8 >/dev/null
bash "$repo/voice-key.sh" off >/dev/null
bash "$repo/voice-key.sh" off >/dev/null
check "targeted disable restores the original file" cmp -s "$bindings" "$sandbox/bindings.orig"
grep -v '^voice_key_' "$state" >"$sandbox/state.unrelated"
check "disable retains unrelated installer metadata" cmp -s "$sandbox/state.unrelated" "$sandbox/state.orig"
check "targeted changes make no desktop IPC calls" test ! -s "$log"
check "targeted changes do not link command overrides" test ! -e "$HOME/.local/share/omarchy-user/bin"
check "targeted changes do not link the plugin" test ! -e "$HOME/.config/omarchy/plugins/felan.bar"
check "targeted changes leave the default agent alone" cmp -s "$HOME/.config/omarchy/defaults/agent" "$sandbox/agent.orig"
check "targeted changes leave the bar alone" bar_is '["omarchy.clock","omarchy.agents"]'
check "targeted changes leave Bash alone" cmp -s "$HOME/.bashrc" "$sandbox/bashrc.orig"
check "targeted changes leave Hyprland PATH alone" cmp -s "$HOME/.config/hypr/hyprland.lua" "$sandbox/hyprland.orig"
check "targeted changes do not create menu entries" test ! -e "$HOME/.config/omarchy/extensions/omarchy-menu.jsonc"
check "targeted changes do not create UWSM environment files" test ! -e "$HOME/.config/uwsm/env"

# The sourceable function is also usable without the wrapper or installer.
bash -c 'set -euo pipefail; source "$1/lib/common.sh"; set_voice_key right-option; set_voice_key F8; set_voice_key Ctrl+Alt+V; set_voice_key off' _ "$repo" >/dev/null
check "sourceable function has the same reversible behavior" cmp -s "$bindings" "$sandbox/bindings.orig"
check "sourceable changes make no desktop IPC calls" test ! -s "$log"
rm -rf "$sandbox"

# ---- Picker choices survive default reinstall and uninstall without losing user edits --------
setup
bindings="$HOME/.config/hypr/bindings.lua"
bash "$repo/install.sh" --yes --bar skip >/dev/null
bash "$repo/voice-key.sh" Ctrl+Shift+Space >/dev/null
cp "$bindings" "$sandbox/bindings.enabled"
bash "$repo/install.sh" --yes --bar skip >/dev/null
check "default reinstall preserves a picker shortcut" cmp -s "$bindings" "$sandbox/bindings.enabled"
printf '%s' '-- Personal suffix: café, without a final newline' >>"$bindings"
bash "$repo/voice-key.sh" F8 >/dev/null
bash "$repo/voice-key.sh" right-option >/dev/null
bash "$repo/voice-key.sh" Super+Shift+V >/dev/null
cat "$sandbox/bindings.orig" >"$sandbox/bindings.edited"
printf '%s' '-- Personal suffix: café, without a final newline' >>"$sandbox/bindings.edited"
bash "$repo/uninstall.sh" >/dev/null
check "switching and uninstall preserve surrounding text and a non-newline suffix" cmp -s "$bindings" "$sandbox/bindings.edited"
check "picker uninstall removes rollback state" test ! -e "$XDG_STATE_HOME/felan-omarchy/state"
rm -rf "$sandbox"

# ---- Files absent or lacking a final newline also roundtrip ----------------------------------
setup
bindings="$HOME/.config/hypr/bindings.lua"
printf '%s' '-- Original file: café, without a final newline' >"$bindings"
cp "$bindings" "$sandbox/bindings.orig"
bash "$repo/voice-key.sh" right-option >/dev/null
bash "$repo/voice-key.sh" right-option >/dev/null
cp "$XDG_STATE_HOME/felan-omarchy/state" "$sandbox/state.enabled"
for mode in F8 Ctrl+Alt+V right-option Super+Shift+V; do
  bash "$repo/voice-key.sh" "$mode" >/dev/null
  check "$mode preserves the missing-newline rollback metadata" cmp -s "$XDG_STATE_HOME/felan-omarchy/state" "$sandbox/state.enabled"
done
bash "$repo/voice-key.sh" off >/dev/null
check "disable restores a missing final newline exactly" cmp -s "$bindings" "$sandbox/bindings.orig"

for mode in right-option F8; do
  bash "$repo/voice-key.sh" "$mode" >/dev/null
  truncate -s -1 "$bindings"
  cp "$bindings" "$sandbox/bindings.no-newline"
  bash "$repo/voice-key.sh" "$mode" >/dev/null
  check "$mode remains idempotent when its end marker lacks a newline" cmp -s "$bindings" "$sandbox/bindings.no-newline"
  bash "$repo/voice-key.sh" off >/dev/null
  check "$mode without an end-marker newline still roundtrips" cmp -s "$bindings" "$sandbox/bindings.orig"
done

bash "$repo/voice-key.sh" F8 >/dev/null
printf '%s' '-- Later user text' >>"$bindings"
bash "$repo/voice-key.sh" Ctrl+Shift+Space >/dev/null
bash "$repo/voice-key.sh" off >/dev/null
cat "$sandbox/bindings.orig" >"$sandbox/bindings.edited"
printf '\n%s' '-- Later user text' >>"$sandbox/bindings.edited"
check "switching retains the added separator when personal text follows" cmp -s "$bindings" "$sandbox/bindings.edited"

rm "$bindings"
bash "$repo/install.sh" --yes --bar skip >/dev/null
check "default install does not create bindings.lua" test ! -e "$bindings"
bash "$repo/voice-key.sh" off >/dev/null
check "disable does not create a missing bindings.lua" test ! -e "$bindings"
bash "$repo/install.sh" --yes --bar skip --voice-key right-option >/dev/null
bash "$repo/install.sh" --yes --bar skip --voice-key right-option >/dev/null
bash "$repo/voice-key.sh" F12 >/dev/null
bash "$repo/voice-key.sh" Ctrl+Alt+V >/dev/null
check "switching keeps ownership of a created bindings.lua" grep -qx 'voice_key_created=1' "$XDG_STATE_HOME/felan-omarchy/state"
bash "$repo/uninstall.sh" >/dev/null
check "uninstall removes a bindings.lua created only for voice" test ! -e "$bindings"

: >"$bindings"
bash "$repo/voice-key.sh" F8 >/dev/null
bash "$repo/voice-key.sh" right-option >/dev/null
bash "$repo/voice-key.sh" off >/dev/null
check "switching does not remove a preexisting empty bindings.lua" test -f "$bindings"
check "the preexisting empty bindings.lua stays empty" test ! -s "$bindings"
rm -rf "$sandbox"

# ---- Malformed blocks fail closed; unrelated configuration is never removed -------------------
for damage in missing-end missing-begin duplicate reversed edited edited-body empty-body new-body nul-body; do
  setup
  bindings="$HOME/.config/hypr/bindings.lua"
  bash "$repo/voice-key.sh" right-option >/dev/null
  case "$damage" in
  missing-end) sed -i '/^-- <<< felan-omarchy voice-key <<</d' "$bindings" ;;
  missing-begin) sed -i '/^-- >>> felan-omarchy voice-key >>>/d' "$bindings" ;;
  duplicate) printf '%s\n' '-- >>> felan-omarchy voice-key >>>' '-- <<< felan-omarchy voice-key <<<' >>"$bindings" ;;
  reversed) sed -i 's/-- >>> felan-omarchy voice-key >>>/END/; s/-- <<< felan-omarchy voice-key <<</-- >>> felan-omarchy voice-key >>>/; s/^END$/-- <<< felan-omarchy voice-key <<</' "$bindings" ;;
  edited) sed -i 's/-- <<< felan-omarchy voice-key <<</-- <<< felan-omarchy voice-key <<< edited/' "$bindings" ;;
  edited-body) sed -i 's/voiceDown/changedCommand/' "$bindings" ;;
  empty-body) sed -i '/^-- >>> felan-omarchy voice-key >>>/,/^-- <<< felan-omarchy voice-key <<</{ /^-- [><]/!d; }' "$bindings" ;;
  new-body)
    bash "$repo/voice-key.sh" F8 >/dev/null
    sed -i 's/"F8"/"F13"/' "$bindings"
    ;;
  nul-body)
    sed 's/voiceDown/voice!Down/' "$bindings" | tr '!' '\000' >"$sandbox/bindings.nul"
    cat "$sandbox/bindings.nul" >"$bindings"
    ;;
  esac
  cp "$bindings" "$sandbox/bindings.damaged"
  cp "$XDG_STATE_HOME/felan-omarchy/state" "$sandbox/state.damaged"
  check "disable rejects $damage block damage" voice_key_rejected off
  check "Right Option rejects $damage block damage" voice_key_rejected right-option
  check "picker shortcut rejects $damage block damage" voice_key_rejected F8
  check "$damage block leaves the file untouched" cmp -s "$bindings" "$sandbox/bindings.damaged"
  uninstall_rejected() { ! bash "$repo/uninstall.sh" >/dev/null 2>&1; }
  check "uninstall stops at $damage block damage" uninstall_rejected
  check "$damage block keeps all rollback state for recovery" cmp -s "$XDG_STATE_HOME/felan-omarchy/state" "$sandbox/state.damaged"
  check "$damage block makes no desktop IPC calls" test ! -s "$log"
  rm -rf "$sandbox"
done

# ---- Only exact canonical IDs are accepted; arguments are never evaluated --------------------
setup
bindings="$HOME/.config/hypr/bindings.lua"
# shellcheck disable=SC2016 # Literal shell payloads must reach the CLI unchanged.
invalid_keys=('' f8 F0 F13 F01 ctrl+alt+v CTRL+ALT+V 'CTRL + ALT + V' 'Ctrl+Shift+space' 'Alt+V'
  'F8; touch "$HOME/INJECTED"' '$(touch "$HOME/INJECTED")'
  "F8\"); os.execute(\"touch $HOME/INJECTED\"); --" $'F8\no.bind("F9", "Injected", "bad")')
for phase in disabled enabled; do
  if [[ $phase == enabled ]]; then bash "$repo/voice-key.sh" F8 >/dev/null; fi
  cp "$bindings" "$sandbox/bindings.before"
  if [[ $phase == enabled ]]; then cp "$XDG_STATE_HOME/felan-omarchy/state" "$sandbox/state.before"; fi
  for mode in "${invalid_keys[@]}"; do
    check "$phase shortcut rejects invalid ID $(printf '%q' "$mode")" voice_key_rejected "$mode"
  done
  check "$phase shortcut rejects missing arguments" voice_key_rejected
  check "$phase shortcut rejects extra arguments" voice_key_rejected F8 off
  invalid_source_key() { ! bash -c 'source "$1/lib/common.sh"; set_voice_key "$2"' _ "$repo" '${touch INJECTED}' >/dev/null 2>&1; }
  check "$phase sourceable function rejects invalid keys" invalid_source_key
  check "$phase invalid keys preserve bindings" cmp -s "$bindings" "$sandbox/bindings.before"
  if [[ $phase == enabled ]]; then
    check "invalid keys preserve rollback metadata" cmp -s "$XDG_STATE_HOME/felan-omarchy/state" "$sandbox/state.before"
  else
    check "invalid keys do not create rollback metadata" test ! -e "$XDG_STATE_HOME/felan-omarchy/state"
  fi
done
check "injection attempts never execute" test ! -e "$HOME/INJECTED"
check "invalid keys make no desktop IPC calls" test ! -s "$log"
rm -rf "$sandbox"

# ---- Invalid opt-ins are rejected before installer side effects -------------------------------
setup
for mode in '' f8 F8 Ctrl+Alt+V; do
  invalid_voice_key() { ! bash "$repo/install.sh" --yes --voice-key "$mode" >/dev/null 2>&1; }
  check "installer rejects invalid voice key '$mode'" invalid_voice_key
done
check "invalid voice key leaves bindings intact" cmp -s "$HOME/.config/hypr/bindings.lua" "$sandbox/bindings.orig"
check "invalid voice key does not start installation" test ! -e "$HOME/.local/share/omarchy-user/bin"
rm -rf "$sandbox"

((failures == 0)) || {
  echo "$failures check(s) failed"
  exit 1
}
echo "all checks passed"
