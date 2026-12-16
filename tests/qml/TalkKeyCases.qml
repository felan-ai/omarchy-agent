import QtQuick
import Quickshell

// Real picker -> node adapter -> bash writer -> private fake compositor.
Scope {
  id: root
  required property var cases
  readonly property var harness: cases.harness
  readonly property var panel: cases.panel
  readonly property var settings: cases.settings
  readonly property var talkKey: panel.talkKey
  property var initial: null
  property var beforeFailure: null
  property var complete: null

  function check(name, got, want) { cases.check(name, got, want) }
  function until(name, condition, next) { cases.until(name, condition, next) }
  function shown(item, text) {
    if (!item || !item.visible) return false
    if (item.text === text && item.textFormat === Text.PlainText) return true
    var children = item.children || []
    return children.some(function(child) { return shown(child, text) })
  }
  function key(code) { panel.viewKey({ key: code, modifiers: 0, text: "", accepted: false }) }
  function filter(text) { cases.find(settings, "voiceFilter").text = text }
  function current() {
    var target = panel.keyTargets[panel.cursor]
    return target ? settings.rows[target.index] : {}
  }
  function pick(value) {
    var index = settings.rows.findIndex(function(row) { return row.value === value || row.action === value })
    panel.pointAt("preference", index)
    check("Talk key target " + value, panel.hasKey("preference", index), true)
    key(Qt.Key_Return)
  }
  function open(next) {
    cases.choose("talkKey")
    until("checked desktop choices and focused filter", function() {
      return !talkKey.busy && settings.rows.length === 17 && cases.find(settings, "voiceFilter").activeFocus
        && !!cases.find(settings, "talkKeyChoice-" + (talkKey.value === "off" ? "right-option" : "off"))
    }, function() {
      check("Talk key picker focuses its filter", cases.find(settings, "voiceFilter").activeFocus, true)
      next()
    })
  }
  function changed(value, next) {
    until("Talk key acknowledgement and restored focus " + value, function() {
      return !talkKey.busy && !settings.picking && panel.panelFlick.parent.activeFocus
    }, function() {
      var row = settings.rows.find(function(row) { return row.field === "talkKey" })
      var label = settings.keyLabel(value)
      check("confirmed Talk key detail " + value, row.detail, label)
      check("Talk key returns focus to its settings row", panel.hasKey("preference", settings.rows.indexOf(row)), true)
      check("live Hold hint follows " + value, cases.find(cases.controls, "voiceHold").text,
        value === "off" ? "Hold to talk" : "Hold " + label + "\nto talk")
      check("shortcut help follows " + value, cases.find(cases.controls, "voiceHold").help,
        value === "off" ? "Hold this button to talk; release to send." : "Hold " + label + " or this button to talk; release to send.")
      next()
    })
  }
  function checked(value) {
    check("current Talk key is first " + value, settings.rows[0].value, value)
    check("current Talk key has a visible check " + value,
      shown(cases.find(settings, "talkKeyChoice-" + value), "✓"), true)
  }
  function unchanged(snapshot, next) {
    harness.fixture("inspect", function(state) {
      check("cancel never changes personal Lua", state.bindings, snapshot.bindings)
      check("cancel never changes writer state", state.state, snapshot.state)
      check("cancel never reloads the desktop", state.reloads, snapshot.reloads)
      check("picker never starts a bridge or engine", state.bridges + state.engines, 0)
      next(state)
    })
  }
  function run(next) {
    complete = next
    harness.fixture("inspect", function(state) {
      initial = state
      checked("off")
      check("busy shortcut visibly explains its conflict",
        shown(cases.find(settings, "talkKeyChoice-Ctrl+Alt+V"), "In use"), true)
      filter("ctrl")
      check("Talk key filters actual rendered rows", settings.rows.map(function(row) { return row.value }).join(","),
        "Ctrl+Alt+V,Ctrl+Shift+Space")
      var busy = settings.rows.findIndex(function(row) { return row.value === "Ctrl+Alt+V" })
      check("busy shortcut is disabled and absent from keyboard targets",
        !cases.find(settings, "talkKeyChoice-Ctrl+Alt+V").enabled
          && !panel.keyTargets.some(function(row) { return row.index === busy }), true)
      settings.activate(busy)
      unchanged(initial, function(afterBusy) {
        check("busy shortcut cannot dispatch a helper", afterBusy.helpers, state.helpers)
        filter("F1")
        key(Qt.Key_Home); check("Home selects F1", current().value, "F1")
        key(Qt.Key_Down); check("Down selects F10", current().value, "F10")
        key(Qt.Key_End); check("End selects F12", current().value, "F12")
        key(Qt.Key_Up); check("Up selects F11", current().value, "F11")
        key(Qt.Key_PageUp); check("PageUp clamps at F1", current().value, "F1")
        key(Qt.Key_PageDown); check("PageDown clamps at F12", current().value, "F12")
        key(Qt.Key_Escape)
        check("Escape clears Talk key filter before closing", settings.picking && panel.query === "", true)
        key(Qt.Key_Escape)
        check("Escape cancels Talk key with focus restored", !settings.picking
          && panel.hasKey("preference", settings.rows.findIndex(function(row) { return row.field === "talkKey" })), true)
        unchanged(initial, function() { open(conflict) })
      })
    })
  }
  function conflict() {
    checked("off")
    pick("right-option")
    check("stock dictation requires a separate explicit decision", settings.confirmingTalkKey, true)
    check("confirmation defaults to Keep dictation before replacement",
      settings.rows.map(function(row) { return row.action }).join(","), "keepDictation,replaceDictation")
    check("Keep dictation is selected by default", current().action, "keepDictation")
    check("confirmation explains which shortcut dictation loses", shown(settings,
      "Right Option ⌥ starts dictation. Use it for Felan Voice instead?"), true)
    check("confirmation contains no visible filter", cases.find(settings, "voiceFilter").visible, false)
    unchanged(initial, function() {
      harness.shot("talk-key-conflict", function() {
        until("confirmation keyboard focus", function() { return panel.panelFlick.parent.activeFocus }, function() {
          key(Qt.Key_Return)
          check("Keep dictation returns to picker without replacing", !settings.confirmingTalkKey && settings.picking, true)
          checked("off")
          pick("right-option")
          key(Qt.Key_Escape)
          check("Escape cancels only the confirmation", !settings.confirmingTalkKey && settings.picking, true)
          unchanged(initial, function() {
            pick("right-option")
            key(Qt.Key_Down)
            check("Down reaches explicit replacement", current().action, "replaceDictation")
            key(Qt.Key_Return)
            changed("right-option", function() {
              harness.fixture("inspect", function(state) {
                check("explicit replacement removes only the stock dictation hold pair",
                  state.binds.filter(function(row) { return row.description.indexOf("dictation (push-to-talk)") >= 0 }).length, 0)
                check("Alt+Space and personal shortcut survive replacement",
                  state.binds.some(function(row) { return row.description === "Toggle dictation" })
                    && state.binds.some(function(row) { return row.description === "Personal action" }), true)
                open(switchKey)
              })
            })
          })
        })
      })
    })
  }
  function switchKey() {
    checked("right-option")
    filter("Ctrl+Shift")
    key(Qt.Key_Home)
    key(Qt.Key_Return)
    changed("Ctrl+Shift+Space", function() {
      open(function() {
        checked("Ctrl+Shift+Space")
        harness.shot("talk-key-checked", function() {
          harness.fixture("fail-next-reload", function(state) {
            beforeFailure = state
            filter("F8")
            key(Qt.Key_Home)
            key(Qt.Key_Return)
            until("failed desktop change rolls back", function() { return !talkKey.busy && talkKey.error !== "" }, rollback)
          })
        })
      })
    })
  }
  function rollback() {
    check("failed write stays in the picker with an actionable error", settings.picking && shown(settings,
      "Could not change the shortcut. Your selection is unchanged. Check again to retry."), true)
    filter("")
    checked("Ctrl+Shift+Space")
    harness.fixture("inspect", function(state) {
      check("failed reload restores exact Lua bytes", state.bindings, beforeFailure.bindings)
      check("failed reload restores exact writer metadata", state.state, beforeFailure.state)
      check("failed reload verifies the rollback with a second reload", state.reloads, beforeFailure.reloads + 2)
      check("failed shortcut never changes the visible hint", cases.find(cases.controls, "voiceHold").text,
        "Hold Ctrl+Shift+Space\nto talk")
      harness.shot("talk-key-rollback", function() {
        pick("retryTalkKey")
        until("shortcut retry clears error", function() { return !talkKey.busy && talkKey.error === "" }, function() {
          checked("Ctrl+Shift+Space")
          pick("off")
          changed("off", function() {
            harness.fixture("inspect", function(off) {
              check("Off restores exact original personal Lua", off.bindings, initial.bindings)
              check("Off preserves personal writer state", off.state.indexOf("personal=keep\n") === 0, true)
              check("Off restores stock Right Option dictation", off.binds.filter(function(row) {
                return row.description.indexOf("dictation (push-to-talk)") >= 0
              }).length, 2)
              check("all desktop choices stay audio-free and bridge-free", off.bridges + off.engines, 0)
              check("desktop choices send no engine commands", off.commands.length, 0)
              open(function() {
                checked("off")
                key(Qt.Key_Escape)
                complete()
              })
            })
          })
        })
      })
    })
  }
}
