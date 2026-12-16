import QtQuick
import Quickshell
import Quickshell.Io

// Short-lived desktop helper only; this never talks to the Voice engine.
Scope {
  id: root
  property string detectedValue: "off"
  property bool blocked: false
  property string _appliedValue: ""
  property bool _preserveValue: false
  readonly property string value: _appliedValue || detectedValue
  readonly property var values: ["off", "right-option", "Ctrl+Alt+V", "Ctrl+Shift+Space", "Super+Shift+V",
    "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12"]
  property var choices: []
  property string error: ""
  property string _operation: ""
  readonly property bool busy: _operation !== ""
  readonly property bool applying: _operation === "apply"
  property string _requestedValue: ""
  property var _response: null
  property int _lines: 0
  property bool _invalid: false
  property bool _discard: false
  property bool _listAgain: false
  signal applied(string selectedValue)

  onDetectedValueChanged: clearOverride()
  function clearOverride() { if (!_preserveValue) _appliedValue = "" }

  function clearError() { error = "" }
  function leave() {
    error = ""
    _discard = true
    _listAgain = false
  }

  function list() {
    error = ""
    if (busy) { _listAgain = true; return }
    if (_preserveValue) { _preserveValue = false; clearOverride() }
    choices = []
    _start("list", "", false)
  }

  function apply(selectedValue, replaceDictation) {
    if (busy || blocked || values.indexOf(selectedValue) < 0) return
    error = ""
    _start("apply", selectedValue, replaceDictation)
  }

  function _start(operation, selectedValue, replaceDictation) {
    _response = null
    _lines = 0
    _invalid = false
    _discard = false
    _requestedValue = selectedValue
    if (operation === "apply") {
      // Watched writes can arrive before reload/rollback is acknowledged.
      _appliedValue = value
      _preserveValue = true
    }
    _operation = operation
    var command = ["node", decodeURIComponent(String(Qt.resolvedUrl("voice-key.mjs")).replace(/^file:\/\//, "")), operation]
    if (operation === "apply") command.push(selectedValue)
    if (replaceDictation) command.push("replace-dictation")
    // Let an in-flight write finish verification or rollback if the shell reloads.
    helper.command = operation === "apply" ? ["setsid", "--fork", "--wait"].concat(command) : command
    deadline.restart()
    helper.running = true
  }

  function _read(line) {
    _lines++
    if (_lines !== 1 || line.length > 8192) { _invalid = true; return }
    try { _response = JSON.parse(line) } catch (_) { _invalid = true }
  }

  function _choices(value) {
    if (!Array.isArray(value) || value.length !== values.length) return null
    var result = [], seen = []
    for (let i = 0; i < value.length; i++) {
      const row = value[i]
      if (!row || values.indexOf(row.value) < 0 || seen.indexOf(row.value) >= 0
          || (row.conflict !== undefined && row.conflict !== "busy" && row.conflict !== "dictation")) return null
      seen.push(row.value)
      result.push({ value: row.value, conflict: row.conflict || "" })
    }
    return result
  }

  function _finished(exitCode) {
    if (!busy) return
    deadline.stop()
    var operation = _operation, result = _response, succeeded = false
    var problem = "failed"
    if (!_invalid && result && typeof result === "object") {
      if (result.ok === false && ["busy", "dictation", "unavailable", "failed", "rollback"].indexOf(result.error) >= 0)
        problem = result.error
      else if (exitCode === 0 && result.ok === true) {
        if (operation === "apply" && result.value === _requestedValue) {
          _preserveValue = false
          _appliedValue = detectedValue === result.value ? "" : result.value
          succeeded = true
        } else if (operation === "list") {
          const parsed = _choices(result.choices)
          if (parsed) { choices = parsed; succeeded = true }
        }
      }
    }
    if (!_discard) error = succeeded ? "" : problem
    var selectedValue = _requestedValue
    _operation = ""
    if (succeeded && operation === "apply") applied(selectedValue)
    if (_listAgain) { _listAgain = false; list() }
  }

  Process {
    id: helper
    stdout: SplitParser { onRead: function(data) { root._read(data) } }
    stderr: SplitParser { onRead: function(data) {} }
    onExited: function(exitCode) { root._finished(exitCode) }
    // Failed starts do not always emit exited.
    onRunningChanged: if (!running) Qt.callLater(function() { if (!helper.running) root._finished(-1) })
  }
  Timer {
    id: deadline
    interval: root.applying ? 60000 : 15000
    onTriggered: { root._invalid = true; helper.running = false }
  }
}
