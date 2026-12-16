import QtQuick
import Quickshell
import Quickshell.Io
import "VoiceModel.js" as Model

// Idle settings reads use the existing daemon socket. Calls and confirmed
// preference changes share the Voice bridge even if the panel closes.
Scope {
  id: root

  required property var daemon
  readonly property bool supported: !!daemon && daemon.connected
    && Array.isArray(daemon.operations) && daemon.operations.indexOf("host.voice.connect") >= 0
  readonly property bool active: _engaged && _error === "" && !_stopping
  readonly property bool inCall: active && (_wantCall || _status.mode === "call")
  readonly property bool held: _gesture.pressed
  readonly property string phase: !active ? "off" : !_ready || _awaitingStart ? "connecting" : _status.phase
  readonly property bool micMuted: _status.micMuted
  readonly property string focus: _status.focus
  readonly property string title: Model.title(focus, _status.sessions, daemon ? daemon.sessions : [])
  readonly property var captions: _status.captions
  readonly property string error: _error
  // Keep the settings page in place while the first save starts a cold engine.
  // Only live choices in _preferences can authorize a write.
  readonly property var preferences: _stopping ? null : _preferences || (_pendingSetting && _settingsOwner ? _pendingSetting.previous : null)
  property var _preferences: null
  readonly property bool saving: _pendingSetting !== null
  property string settingsError: ""
  property var _pendingSetting: null
  property QtObject _settingsOwner: null
  property int _settingsGeneration: 0
  property string _saveError: ""
  property string searchFocus: ""
  onSearchFocusChanged: if (searchFocus && active && _ready && !_awaitingStart && searchFocus !== focus)
    _write({ type: "focus", session: searchFocus })

  property var _status: Model.idleStatus()
  property var _gesture: Model.initialGesture()
  property string _error: ""
  property bool _engaged: false
  property bool _wantCall: false
  property bool _callSent: false
  property bool _holdIntent: false
  property bool _awaitingStart: false
  property bool _ready: false
  property bool _started: false
  property bool _processActive: false
  property bool _stopping: false
  property bool _keySent: false
  property bool _endSent: false
  property bool _terminateSent: false
  property string _focusPending: ""
  property double _lastKeyDown: -1000

  function showSettings(owner) {
    if (!supported) return
    _cancelSettingsRead()
    _settingsOwner = owner
    settingsError = ""
    if (_stopping) return
    if (!_processActive && !_engaged && !held && daemon.operations.indexOf("config.get") >= 0
        && daemon.operations.indexOf("host.voice.models") >= 0 && typeof daemon.request === "function") {
      _readSettings()
      return
    }
    _ensureBridge()
    if (_ready && !_preferences) choicesDeadline.restart()
  }

  function _cancelSettingsRead() {
    ++_settingsGeneration
    readDeadline.stop()
  }

  function _readSettings() {
    _preferences = null
    var generation = _settingsGeneration
    var source = daemon
    var config = null
    var models = null
    var current = function() {
      return generation === root._settingsGeneration && root._settingsOwner && root.daemon === source
        && root.supported && !root._processActive
    }
    var finish = function() {
      if (config === null || models === null) return
      var prefs = Model.projectPreferences(config, models)
      if (!prefs) { root._fallbackSettings(); return }
      root._cancelSettingsRead()
      root._preferences = prefs
    }
    readDeadline.restart()
    try {
      source.request("config.get", { scope: "global" }, function(result, error) {
        if (!current()) return
        config = error ? null : Model.voiceConfig(result)
        if (config === null) { root._fallbackSettings(); return }
        finish()
      })
      source.request("host.voice.models", {}, function(result, error) {
        if (!current()) return
        models = error ? null : Model.voiceModels(result)
        if (models === null) { root._fallbackSettings(); return }
        finish()
      })
    } catch (_) { if (current()) _fallbackSettings() }
  }

  function _fallbackSettings() {
    _cancelSettingsRead()
    if (_settingsOwner && supported && !_stopping) _ensureBridge()
  }

  function hideSettings(owner) {
    if (_settingsOwner !== owner) return
    _cancelSettingsRead()
    _settingsOwner = null
    if (!saving) choicesDeadline.stop()
    if (!_processActive) _preferences = null
    _detachIfIdle()
  }

  function _detachIfIdle() {
    if (!_processActive || _stopping || _settingsOwner || saving || _engaged || held) return
    _stopping = true
    _closeBridge()
  }

  function setPreference(field, value) {
    if (!_settingsOwner || !preferences || saving || !supported
        || !Model.settingAllowed(preferences, field, value) || preferences[field] === value) return
    settingsError = ""
    _pendingSetting = { field: field, value: value, sent: false, previous: preferences }
    _ensureBridge()
    _dispatchSetting()
  }

  function _dispatchSetting() {
    if (!saving || _pendingSetting.sent || !_ready || _stopping || !_preferences) return
    if ((_pendingSetting.field === "voice" && _pendingSetting.previous.model !== _preferences.model)
        || !Model.settingAllowed(_preferences, _pendingSetting.field, _pendingSetting.value)) {
      _saved("That voice option is no longer available.")
      return
    }
    var change = {}
    change[_pendingSetting.field] = _pendingSetting.value === "" ? null : _pendingSetting.value
    _pendingSetting = Object.assign({}, _pendingSetting, { sent: true })
    saveDeadline.restart()
    _write({ type: "settings", settings: change })
  }

  function _saved(reason) {
    saveDeadline.stop()
    _pendingSetting = null
    settingsError = reason
    _detachIfIdle()
  }

  function startCall() {
    if (inCall || _stopping) return
    if (!_available()) return
    holdTimer.stop()
    lostPress.stop()
    _gesture = Model.initialGesture()
    _holdIntent = false
    _wantCall = true
    _engaged = true
    _error = ""
    _awaitingStart = true
    connectDeadline.restart()
    _ensureBridge()
    _dispatchIntent()
  }

  function end() { _abort("", true) }
  function cancel() { _abort("") }

  function down() {
    if (_gesture.pressed || _stopping || !_available()) return
    _gesture = Model.down(_gesture, Date.now())
    holdTimer.interval = Model.HOLD_MS
    holdTimer.restart()
    lostPress.restart()
  }

  function up() {
    if (!_gesture.pressed) return
    var next = Model.up(_gesture, Date.now())
    _gesture = next.state
    holdTimer.stop()
    lostPress.stop()
    _holdIntent = false
    if (_keySent) {
      _write({ type: "key", action: "up" })
      _keySent = false
      if (!inCall) muteDeadline.restart()
    }
    // Never let a queued down survive release, including a peer that is still
    // connecting after the bridge itself has become ready.
    if (!inCall && _engaged && (!_ready || _awaitingStart || _status.phase === "connecting" || _status.phase === "off")) _abort("")
    if (next.toggle) {
      if (inCall) end()
      else startCall()
    }
    _detachIfIdle()
  }

  // Retry is an explicit new call, never a replay of a released PTT press.
  function retry() { startCall() }

  function dismiss() {
    if (_engaged) _abort("")
    _error = ""
  }

  function _available() {
    if (supported) return true
    _error = daemon && daemon.connected ? "This Felan daemon does not support Voice." : "Felan is disconnected."
    return false
  }

  function _hold() {
    if (!_gesture.pressed || _stopping || !supported || inCall) return
    // Older engines retain a short up as a pending tap. Space forwarded downs
    // beyond that window as well as having the bridge clean up modern builds.
    var delay = _lastKeyDown + Model.DOUBLE_MS + 1 - Date.now()
    if (delay > 0) {
      holdTimer.interval = delay
      holdTimer.restart()
      return
    }
    _gesture = Model.hold(_gesture)
    _holdIntent = true
    _engaged = true
    _error = ""
    if (!_ready || _status.phase === "off") {
      _awaitingStart = true
      connectDeadline.restart()
    }
    _ensureBridge()
    _dispatchIntent()
  }

  function _ensureBridge() {
    if (_processActive) return
    _cancelSettingsRead()
    _preferences = null
    _processActive = true
    _ready = false
    _started = false
    _endSent = false
    _terminateSent = false
    _focusPending = ""
    bridge.stdinEnabled = true
    // Requires util-linux setsid: Quickshell may SIGKILL its immediate child
    // on reload. The forked bridge survives long enough to clean up on EOF.
    bridge.command = ["setsid", "--fork", "--wait", "node", decodeURIComponent(String(Qt.resolvedUrl("voice-bridge.mjs")).replace(/^file:\/\//, "")), daemon.felanCommand]
    readyDeadline.restart()
    bridge.running = true
  }

  function _write(command) {
    if (_started && bridge.running) bridge.write(JSON.stringify(command) + "\n")
  }

  function _dispatchIntent() {
    if (!_ready || _stopping || _status.mode === "call") return
    var call = _wantCall && !_callSent
    var hold = _holdIntent && _gesture.pressed && !_keySent
    if (!call && !hold) return
    if (_focusPending !== "") {
      if (_status.focus !== _focusPending) return
      _focusPending = ""
    }
    var target = searchFocus || Model.waitingFocus(daemon.sessions, _status.sessions)
    if (target && target !== _status.focus) {
      _focusPending = target
      _write({ type: "focus", session: target })
      return
    }
    if (call) {
      _callSent = true
      _write({ type: "call.start" })
    }
    if (hold) {
      _keySent = true
      _lastKeyDown = Date.now()
      _write({ type: "key", action: "down" })
    }
  }

  function _receive(line) {
    if (!_processActive) return
    var message
    try { message = JSON.parse(line) } catch (_) { _abort("Invalid Voice bridge response."); return }
    if (message && message.type === "error") {
      _abort(Model.clean(message.error, 400) || "Voice could not connect.")
      return
    }
    if (message && message.type === "settings.error") {
      if (saving) _saved(Model.clean(message.error, 400))
      return
    }
    var status = message && message.type === "status" ? Model.status(message.status) : null
    if (!status) { _abort("Invalid Voice bridge status."); return }
    var staleError = status.phase === "off" && !_callSent && !_keySent && (_wantCall || _holdIntent)
      && (!_ready || (_focusPending !== "" && status.error === _status.error))
    _status = status
    // Keep an open picker and its scroll position stable across caption frames.
    if (JSON.stringify(_preferences) !== JSON.stringify(status.preferences)) _preferences = status.preferences
    _ready = true
    readyDeadline.stop()
    if (_stopping) {
      if (status.phase === "off" && status.micMuted) {
        if (_endSent && _settingsOwner && supported && !_error && bridge.stdinEnabled) {
          stopDeadline.stop()
          _endSent = _stopping = false
        } else _closeBridge()
      }
      return
    }
    if (_preferences) choicesDeadline.stop()
    else if ((_settingsOwner || saving) && !settingsError && !choicesDeadline.running) choicesDeadline.start()
    // Voice v1 acknowledges saves in ordinary status frames, interleaved with
    // captions. A rejected preference must not hang up a healthy call.
    if (saving && _pendingSetting.sent && _preferences && _preferences[_pendingSetting.field] === _pendingSetting.value) _saved("")
    else if (saving && _pendingSetting.sent && status.error) {
      _saveError = status.error
      _saved(status.error)
    }
    if (!status.error) _saveError = ""
    _dispatchSetting()
    if (!_engaged) {
      if (status.mode !== "call" || status.phase === "off") return
      _engaged = true
    }
    // The engine retains the last failure while off, including focus updates.
    // Ignore only that unchanged pre-start error, never a new start failure.
    if (status.error && !staleError && (status.error !== _saveError || status.phase === "off")) {
      _abort(status.error)
      return
    }
    // Joining an existing call consumes the start intent. Otherwise a remote
    // hangup would replay it, unexpectedly opening a new microphone session.
    if (status.mode === "call") {
      _wantCall = _holdIntent = _awaitingStart = false
      _focusPending = ""
    } else if ((_callSent || _keySent) && status.phase !== "off") _awaitingStart = false
    if (!_awaitingStart && (status.phase === "listening" || status.phase === "speaking")) connectDeadline.stop()
    if (status.micMuted) muteDeadline.stop()
    else if (!_keySent && !_wantCall && status.mode !== "call" && !muteDeadline.running) muteDeadline.start()
    _dispatchIntent()
    if (!_awaitingStart && status.phase === "off" && !_gesture.pressed) {
      _engaged = false
      _wantCall = _callSent = false
      _detachIfIdle()
    }
  }

  function _abort(reason, explicitEnd) {
    _cancelSettingsRead()
    var detach = !explicitEnd && (!_engaged || (_status.mode === "call" && !_callSent))
    if (reason) {
      if (_engaged) _error = Model.clean(reason, 400)
      else settingsError = Model.clean(reason, 400)
    }
    _gesture = Model.initialGesture()
    _wantCall = false
    _callSent = false
    _holdIntent = false
    _focusPending = ""
    _engaged = false
    _awaitingStart = false
    holdTimer.stop()
    lostPress.stop()
    readyDeadline.stop()
    connectDeadline.stop()
    muteDeadline.stop()
    _stopping = _processActive
    if (saving) _saved(Model.clean(reason, 400) || "Voice settings change was interrupted. Try again.")
    if (!_processActive) { _preferences = null; return }
    if (_keySent) _write({ type: "key", action: "up" })
    _keySent = false
    if (detach) _closeBridge()
    else if (_ready && !_endSent) {
      _endSent = true
      _write({ type: "call.end" })
      stopDeadline.interval = 2000
      stopDeadline.restart()
    } else if (!_ready) _closeBridge()
  }

  function _closeBridge() {
    // EOF gives the bridge a chance to release its socket/owned call before
    // the kill fallback. A cold abort has never forwarded a microphone command.
    bridge.stdinEnabled = false
    stopDeadline.interval = 1000
    stopDeadline.restart()
  }

  function _finished() {
    if (!_processActive) return
    if (!_stopping && _engaged && _error === "") _error = "The Voice bridge stopped. Try again."
    if ((_settingsOwner || saving) && !_stopping) settingsError = "The Voice bridge stopped. Try again."
    choicesDeadline.stop()
    saveDeadline.stop()
    _pendingSetting = null
    _saveError = ""
    _preferences = null
    _processActive = false
    _stopping = false
    _started = false
    _ready = false
    _keySent = false
    _wantCall = false
    _callSent = false
    _holdIntent = false
    _focusPending = ""
    _engaged = false
    _awaitingStart = false
    _gesture = Model.initialGesture()
    // A lost bridge is not proof that the shared engine muted its microphone.
    _status = Object.assign(Model.idleStatus(), { micMuted: _status.micMuted })
    holdTimer.stop()
    lostPress.stop()
    readyDeadline.stop()
    connectDeadline.stop()
    muteDeadline.stop()
    stopDeadline.stop()
    if (_settingsOwner && supported && !settingsError) Qt.callLater(function() {
      if (root._settingsOwner) root.showSettings(root._settingsOwner)
    })
  }

  onDaemonChanged: {
    _cancelSettingsRead()
    if (!_processActive) _preferences = null
  }
  onSupportedChanged: if (!supported) {
    _cancelSettingsRead()
    if (!_processActive) _preferences = null
    if (_processActive || held || _settingsOwner) _abort("Felan Voice disconnected. Try again.")
  }
  Component.onDestruction: {
    // The setsid child receives EOF even if teardown kills its waiting parent.
    // The bridge independently releases owned input/calls if writes are lost.
    _settingsOwner = null
    _abort("")
    bridge.stdinEnabled = false
  }

  Process {
    id: bridge
    stdinEnabled: true
    stdout: SplitParser { onRead: function(data) { root._receive(data) } }
    // Never surface raw stderr, which may contain local paths or diagnostics.
    stderr: SplitParser { onRead: function(data) {} }
    onStarted: root._started = true
    onExited: root._finished()
    onRunningChanged: if (!running) Qt.callLater(function() { if (!bridge.running) root._finished() })
  }

  Timer { id: holdTimer; interval: 250; onTriggered: root._hold() }
  Timer { id: lostPress; interval: 30000; onTriggered: root._abort("Voice hold timed out. Release and try again.") }
  Timer { id: readyDeadline; interval: 15000; onTriggered: root._abort("Voice bridge connection timed out. Try again.") }
  Timer { id: readDeadline; interval: 2000; onTriggered: root._fallbackSettings() }
  Timer {
    id: choicesDeadline; interval: 5000
    onTriggered: {
      root.settingsError = "Voice settings unavailable. Check /login or update Felan."
      if (root.saving && !root._pendingSetting.sent) root._saved(root.settingsError)
    }
  }
  Timer { id: saveDeadline; interval: 8000; onTriggered: root._saved("Felan did not confirm the change. Try again.") }
  Timer { id: connectDeadline; interval: 45000; onTriggered: root._abort("Voice connection timed out. Try again.") }
  Timer { id: muteDeadline; interval: 2000; onTriggered: root._abort("Voice did not confirm microphone release. Try again.") }
  Timer {
    id: stopDeadline
    interval: 2000
    onTriggered: {
      if (root._error === "") root._error = "Voice shutdown timed out. Try again."
      bridge.stdinEnabled = false
      if (root._terminateSent) bridge.signal(9)
      else {
        root._terminateSent = true
        bridge.running = false
        interval = 1000
        restart()
      }
    }
  }
}
