import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes
import Qt.labs.folderlistmodel
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Felan in the Omarchy bar: one icon that says whether a session needs you,
// and a panel with the daemon's state, its sessions, and the weekly limits of
// every subscription, each opening to all of its limits. The panel turns into
// a search of every session, or a folder picker for a new one.
Panel {
  id: root
  moduleName: "felan.bar"
  ipcTarget: "felan.bar"
  manageIpc: false

  readonly property Item panelFlick: panel.loadedContent ? panel.loadedContent.panelFlick : null

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color accent: Commons.Color.accent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color track: Util.alpha(foreground, 0.14)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // Countdowns and ages read this, so the panel stays right while it sits open.
  property double nowMs: Date.now()
  // The tile whose limits are open below the row, "" for none.
  property string openTile: ""
  property bool moreOpen: false
  property bool adding: false
  property bool cursorActive: false
  property int cursor: 0

  // Home, session search, folder picker or Voice settings.
  property string view: "home"
  onViewChanged: if (view !== "home") moreOpen = false
  // What is typed in the view's filter line.
  property string query: ""
  property string folder: ""
  // The subfolders of `folder`, { name, path }, once read.
  property var folderEntries: []
  property bool folderReady: false
  readonly property var searchResults: Model.searchSessions(felan.allSessions, query, 50)
  readonly property var folderMatches: Model.filterFolders(folderEntries, query, 300)
  readonly property var crumbs: Model.folderCrumbs(folder, felan.home, 5)

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  property alias daemon: felan

  Daemon {
    id: felan
    panelOpen: root.opened
    clientVersion: "felan-bar/0.1.0"
    onSignedIn: function(setupId) { root.openTile = "" }
  }

  // ShellIpc elects one handler for the desktop. Other monitors render that
  // owner's controller; their idle controllers never start a bridge. Losing
  // the owner ends its call, and a replacement starts idle (also on reload).
  property alias ownedVoice: voiceController
  readonly property var voiceHost: {
    var revision = Commons.IpcRegistry.revision
    var handler = Commons.IpcRegistry.handlerFor(root.ipcTarget)
    return handler ? handler.voiceHost() : null
  }
  readonly property var voice: voiceHost ? voiceHost.ownedVoice : null
  readonly property var voiceDaemon: voiceHost ? voiceHost.daemon : null
  readonly property bool voiceConnected: !!voiceDaemon && voiceDaemon.connected
  readonly property var panelSettings: panel.loadedContent ? panel.loadedContent.voiceSettings : null
  readonly property var panelVoiceControls: panel.loadedContent ? panel.loadedContent.voiceControls : null
  readonly property var voiceActions: panelVoiceControls ? panelVoiceControls.actions : []
  readonly property string voiceCursorKind: cursorActive && cursor >= 0 && cursor < keyTargets.length
    ? keyTargets[cursor].kind : ""
  readonly property bool voiceLocked: !!bar && !!bar.sessionLocked
  onVoiceLockedChanged: if (voiceLocked) {
    moreOpen = false
    if (view === "voice") showHome(false)
    voiceController.cancel()
  }
  readonly property bool canConfigureVoice: felan.connected && voiceConnected && !!voice && voice.supported && !voiceLocked
  onCanConfigureVoiceChanged: if (!canConfigureVoice && view === "voice") showHome(false)
  property alias talkKey: talkKeyController
  readonly property string shortcutValue: talkKeyController.value
  readonly property bool shortcutEnabled: shortcutValue !== "off"
  readonly property string shortcutLabel: shortcutValue === "right-option" ? strings.t("voice.rightOption")
    : shortcutValue === "off" ? strings.t("voice.panelOnly") : shortcutValue

  Voice { id: voiceController; daemon: felan }
  VoiceKey {
    id: talkKeyController
    detectedValue: root.managedVoiceShortcut(voiceBindings.text)
    blocked: !root.opened || root.voiceLocked || !root.canConfigureVoice
      || !root.voice || root.voice.active || root.voice.held || root.voice.saving
  }

  // Only an explicit search selection steers an ongoing conversation. Never
  // start Voice just because the user is browsing sessions.
  Binding {
    target: root.voice
    property: "searchFocus"
    when: !!root.voice && root.opened && !root.voiceLocked && root.view === "search"
    value: root.query.trim() && root.cursorActive && root.cursor < root.searchResults.rows.length
      ? root.searchResults.rows[root.cursor].session : ""
  }

  Commons.WatchedFile {
    id: voiceBindings
    path: (Quickshell.env("HOME") || "") + "/.config/hypr/bindings.lua"
    onTextChanged: talkKeyController.clearOverride()
  }

  // Only advertise the opt-in installed by lib/common.sh, never an arbitrary
  // mention or a commented command. Reading Lua does not execute it.
  function managedVoiceShortcut(text) {
    var lines = text.split("\n")
    var begin = "-- >>> felan-omarchy voice-key >>>"
    var end = "-- <<< felan-omarchy voice-key <<<"
    var first = -1, last = -1, starts = 0, ends = 0
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].indexOf(begin) >= 0) { starts++; if (lines[i] === begin) first = i }
      if (lines[i].indexOf(end) >= 0) { ends++; if (lines[i] === end) last = i }
    }
    if (starts !== 1 || ends !== 1 || first < 0 || last <= first) return "off"
    var managed = lines.slice(first + 1, last).join("\n")
    if (/--\[=*\[/.test(managed)) return "off"
    var block = managed.split("\n").filter(function(line) { return !/^\s*--/.test(line) }).join("\n")
    if ((block.match(/o\.bind_hold\(/g) || []).length !== 1) return "off"
    if (/^\s*o\.bind_hold\(key, "Start Felan Voice", "omarchy-shell felan\.bar voiceDown", "Release Felan Voice", "omarchy-shell felan\.bar voiceUp", hold\)\s*$/m.test(block)) return "right-option"
    var match = /^\s*o\.bind_hold\("(F[1-9]|F1[0-2]|CTRL \+ ALT \+ V|CTRL \+ SHIFT \+ SPACE|SUPER \+ SHIFT \+ V)", "Start Felan Voice", "omarchy-shell felan\.bar voiceDown", "Release Felan Voice", "omarchy-shell felan\.bar voiceUp"\)\s*$/m.exec(block)
    if (!match) return "off"
    return ({ "CTRL + ALT + V": "Ctrl+Alt+V", "CTRL + SHIFT + SPACE": "Ctrl+Shift+Space",
      "SUPER + SHIFT + V": "Super+Shift+V" })[match[1]] || match[1]
  }

  // Resolve only actual daemon rows: a voice title/id is not enough to pick
  // the session's working directory. Search the full list on explicit demand.
  property string pendingVoiceSession: ""
  function openVoiceSession() {
    if (!voice || !voice.focus || !voiceConnected) return
    pendingVoiceSession = voice.focus
    if (!resolveVoiceSession()) voiceDaemon.loadAllSessions()
  }

  function resolveVoiceSession() {
    if (pendingVoiceSession === "" || !voiceConnected) return false
    var rows = voiceDaemon.sessions.concat(voiceDaemon.allSessions)
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].session !== pendingVoiceSession) continue
      pendingVoiceSession = ""
      openSession(rows[i])
      return true
    }
    return false
  }

  Connections {
    target: root.voiceDaemon
    function onAllLoadingChanged() {
      if (!root.voiceDaemon.allLoading && !root.resolveVoiceSession()) root.pendingVoiceSession = ""
    }
    function onConnectedChanged() { if (!root.voiceConnected) root.pendingVoiceSession = "" }
  }

  // ---- What the panel says -----------------------------------------------------------

  readonly property bool stopped: !felan.connected && felan.attempted && felan.action === "" && !felan.cliMissing
  readonly property var firstWaiting: {
    for (var i = 0; i < felan.sessions.length; i++) if (felan.sessions[i].state === "waiting") return felan.sessions[i]
    return null
  }
  readonly property var openTileData: {
    for (var i = 0; i < felan.tiles.length; i++) if (felan.tiles[i].id === openTile) return felan.tiles[i]
    // A subscription picked from the + list has no tile until it is signed in.
    if (felan.signIn && openTile === "signin:" + felan.signIn.setupId)
      return { id: openTile, setupId: felan.signIn.setupId, name: felan.signIn.name, icon: "", via: "", signedIn: false, windows: [], error: "" }
    return null
  }

  readonly property string statusLine: {
    if (felan.cliMissing) return strings.t("status.notInstalled")
    if (felan.action === "start") return strings.t("status.starting")
    if (felan.action === "stop") return strings.t("status.stopping")
    if (felan.action === "restart") return strings.t("status.restarting")
    if (!felan.connected) return felan.attempted ? strings.t("status.stopped") : strings.t("status.connecting")
    if (felan.host && felan.host.state === "draining") return strings.t("status.draining")
    if (felan.host && felan.host.state === "blocked") return strings.t("status.blocked")
    if (felan.waitingCount > 0) return strings.tn("status.waiting", felan.waitingCount).arg(Commons.I18n.formatNumber(felan.waitingCount))
    if (felan.runningCount > 0) return strings.tn("status.running", felan.runningCount).arg(Commons.I18n.formatNumber(felan.runningCount))
    return strings.t("status.ready")
  }

  // At most one thing asks for attention, the most pressing first.
  readonly property string noticeKind: {
    if (felan.cliMissing) return "install"
    if (felan.actionError !== "") return "error"
    if (firstWaiting) return "waiting"
    if (felan.update && felan.update.available) return "update"
    return ""
  }

  readonly property color barIconColor: voice && (voice.error !== "" || (voice.active && !voice.micMuted)) ? urgent
    : voice && (voice.active || voice.held) ? accent : felan.barState === "off" ? Qt.darker(barForeground, 1.55)
    : felan.barState === "attention" ? urgent : barForeground

  function duration(ms) {
    return Model.durationParts(ms).map(function(part) {
      return strings.t("unit." + part[1]).arg(Commons.I18n.formatNumber(part[0]))
    }).join(" ")
  }

  function ago(ms) {
    if (!ms) return ""
    if (nowMs - ms < 60000) return strings.t("time.now")
    return strings.t("time.ago").arg(duration(nowMs - ms))
  }

  function limitName(w) {
    var name = Model.windowName(w)
    var base = name.key === "hours" ? strings.t("limit.hours").arg(Commons.I18n.formatNumber(name.count))
      : name.key === "other" ? name.label
      : strings.t("limit." + name.key)
    return name.prefix ? strings.t("limit.prefixed").arg(name.prefix).arg(base) : base
  }

  function percent(value) {
    return Commons.I18n.formatNumber(Math.round(value))
  }

  function toneColor(tone) {
    return tone === "critical" ? urgent : tone === "warn" ? accent : foreground
  }

  function sessionStateText(row) {
    if (row.state === "idle") return ago(row.lastActivity)
    return strings.t("session." + row.state)
  }

  function sessionMeta(row) {
    var parts = [row.place]
    if (row.subagents > 0) parts.push(strings.tn("session.subagents", row.subagents).arg(Commons.I18n.formatNumber(row.subagents)))
    if (row.model) parts.push(row.model)
    return parts.join("  ·  ")
  }

  // ---- Keyboard ---------------------------------------------------------------------
  // Everything that does something, in reading order. Up and down walk it,
  // and so do left and right, which moves along the row of tiles.

  readonly property var keyTargets: {
    var t = []
    if (!opened || voiceLocked) return t
    if (view === "home" && moreOpen) {
      if (canConfigureVoice) t.push({ kind: "settings" })
      if (!felan.cliMissing) t.push({ kind: "logs" })
      if (felan.connected && felan.action === "") t.push({ kind: "restart" }, { kind: "stop" })
      return t
    }
    if (view === "voice") {
      if (panelSettings) for (var p = 0; p < panelSettings.rows.length; p++) {
        if (panelSettings.field !== "talkKey" || !panelSettings.rows[p].disabled) t.push({ kind: "preference", index: p })
      }
      // Enter in an empty filter must never fall through to End call.
      return panelSettings && panelSettings.picking ? t : withVoiceTargets(t)
    }
    if (view === "search") {
      for (var r = 0; r < searchResults.rows.length; r++) t.push({ kind: "result", index: r })
      return t.length ? withVoiceTargets(t) : t
    }
    if (view === "folder") {
      t.push({ kind: "here" })
      for (var f = 0; f < folderMatches.length; f++) t.push({ kind: "folder", index: f })
      return withVoiceTargets(t)
    }
    t.push({ kind: "new" }, { kind: "newIn" }, { kind: "more" })
    if (noticeKind === "waiting" || noticeKind === "update") t.push({ kind: "notice" })
    if (stopped) t.push({ kind: "start" }, { kind: "logs" })
    if (felan.connected) {
      var shown = Math.min(5, felan.sessions.length)
      for (var i = 0; i < shown; i++) t.push({ kind: "session", index: i })
      if (felan.sessions.length > 0) t.push({ kind: "allSessions" })
      for (var j = 0; j < felan.tiles.length; j++) t.push({ kind: "tile", index: j })
      if (felan.addable.length > 0 && felan.canSignIn) t.push({ kind: "add" })
      if (adding) for (var k = 0; k < felan.addable.length; k++) t.push({ kind: "provider", index: k })
      if (openTileData && felan.signIn) t.push({ kind: "signinCancel" })
    }
    return withVoiceTargets(t)
  }

  function withVoiceTargets(targets) {
    for (var i = 0; i < voiceActions.length; i++) targets.push({ kind: voiceActions[i] })
    return targets
  }

  function hasKey(kind, index) {
    if (!cursorActive || cursor < 0 || cursor >= keyTargets.length) return false
    var target = keyTargets[cursor]
    return target.kind === kind && (index === undefined || target.index === index)
  }

  function pointAt(kind, index) {
    for (var i = 0; i < keyTargets.length; i++) {
      if (keyTargets[i].kind === kind && (index === undefined || keyTargets[i].index === index)) {
        cursor = i
        cursorActive = true
        return
      }
    }
  }

  function moveKey(dx, dy) {
    if (!cursorActive) {
      cursorActive = true
      return
    }
    var step = dy !== 0 ? dy : dx
    cursor = Math.max(0, Math.min(keyTargets.length - 1, cursor + step))
  }

  function activate(modifiers) {
    if (!opened || voiceLocked || !cursorActive || cursor < 0 || cursor >= keyTargets.length) return
    var target = keyTargets[cursor]
    if (moreOpen) { activateMore(target.kind); return }
    if (target.kind.indexOf("voice") === 0) {
      if (panelVoiceControls) panelVoiceControls.activate(target.kind)
      return
    }
    switch (target.kind) {
    case "new": if (!felan.cliMissing) newSession(); break
    case "newIn": if (!felan.cliMissing) showFolders(); break
    case "more": toggleMore(true); break
    case "preference": panelSettings.activate(target.index); break
    case "notice": noticeAction(); break
    case "start": if (view === "home" && stopped) felan.daemonCommand("start"); break
    case "logs":
      if (view === "home" && stopped) { felan.showLogs(); close() }
      break
    case "session": openSession(felan.sessions[target.index]); break
    case "allSessions": showSearch(); break
    case "result": openSession(searchResults.rows[target.index]); break
    // Enter after typing is about what was typed: nothing matching (or read
    // yet) starts nothing.
    case "here": if (query === "" || folderMatches.length > 0) startIn(folder); break
    case "folder":
      if (modifiers & (Qt.ShiftModifier | Qt.ControlModifier)) startIn(folderMatches[target.index].path)
      else enterFolder(folderMatches[target.index].path)
      break
    case "tile": toggleTile(felan.tiles[target.index]); break
    case "add": toggleAdding(); break
    case "provider": startSignIn(felan.addable[target.index].id, felan.addable[target.index].label); break
    case "signinCancel": cancelSignIn(); break
    }
  }

  // ---- Actions ----------------------------------------------------------------------

  function toggleMore(keyboard) {
    if (!opened || view !== "home" || voiceLocked) return
    if (moreOpen) { closeMore(); return }
    if (panelFlick) panelFlick.contentY = 0
    moreOpen = true
    cursor = 0
    cursorActive = !!keyboard
    pointerGate.reset()
    focusContent(false)
  }

  function closeMore() {
    moreOpen = false
    pointAt("more")
    pointerGate.reset()
    focusContent(false)
  }

  function activateMore(kind) {
    if (!opened || view !== "home" || !moreOpen || voiceLocked) return
    if (kind === "settings") { showVoiceSettings(); return }
    if (kind === "logs" && !felan.cliMissing) {
      closeMore()
      felan.showLogs()
      close()
    } else if ((kind === "restart" || kind === "stop") && felan.connected && felan.action === "") {
      closeMore()
      felan.daemonCommand(kind)
    }
  }

  function newSession() {
    felan.newSession()
    close()
  }

  function openSession(row) {
    felan.openSession(row)
    close()
  }

  // ---- Search and folder views --------------------------------------------------------

  function showSearch() {
    view = "search"
    setQuery("")
    felan.loadAllSessions()
    focusContent(true)
  }

  function showFolders() {
    enterFolder(felan.home || "/")
    view = "folder"
    focusContent(true)
  }

  function showVoiceSettings() {
    if (!opened || view !== "home" || !canConfigureVoice) return
    moreOpen = false
    view = "voice"
    setQuery("")
    if (panelFlick) panelFlick.contentY = 0
    voice.showSettings(root)
    focusContent(false)
  }

  // Back from a view; from the keyboard, the cursor lands where it left.
  function showHome(keyboard) {
    var from = view
    if (from === "voice" && voice) voice.hideSettings(root)
    view = "home"
    query = ""
    cursorActive = false
    cursor = 0
    if (keyboard) pointAt(from === "voice" ? "more" : from === "search" ? "allSessions" : "newIn")
    if (panelFlick) panelFlick.contentY = 0
    focusContent(false)
  }

  function focusContent(filter) {
    Qt.callLater(function() {
      var content = panel.loadedContent
      if (!root.opened || !content) return
      if (filter) content.filterInput.forceActiveFocus()
      else if (root.moreOpen) content.menuKeys.forceActiveFocus()
      else content.forceActiveFocus()
    })
  }

  // Typing puts the cursor on the first match: in a folder, the first
  // subfolder, so Enter goes into it; with nothing typed, on starting here.
  function setQuery(text) {
    query = text
    cursorActive = true
    cursor = view === "folder" && text !== "" && folderMatches.length > 0 ? 1 : 0
    pointerGate.reset()
  }

  function moveInView(step) {
    pointerGate.reset()
    cursorActive = true
    cursor = Math.max(0, Math.min(keyTargets.length - 1, cursor + step))
  }

  function enterFolder(path) {
    if (!path) return
    // The model reads nothing new for the folder it has.
    if (path === folder) {
      setQuery("")
      return
    }
    // Cleared first: a folder that is gone is read out while `folder` is set.
    folderEntries = []
    folderReady = false
    folder = path
    setQuery("")
  }

  // The subfolders of `path`, once its model has read it. A model made for a
  // folder that is gone reads the shell's own folder instead, which this leaves out.
  function readFolder(model, path) {
    if (path !== folder || model.status !== FolderListModel.Ready) return
    var entries = []
    for (var i = 0; i < model.count && i < 5000; i++) {
      var entry = String(model.get(i, "filePath"))
      if (Model.parentFolder(entry) === path) entries.push({ name: String(model.get(i, "fileName")), path: entry })
    }
    var first = !folderReady
    folderEntries = entries
    folderReady = true
    // Typed before the folder was read: the first match takes the cursor.
    if (first && query !== "" && cursor === 0 && folderMatches.length > 0) cursor = 1
  }

  function startIn(path) {
    if (!path) return
    felan.newSession(path)
    close()
  }

  // Keys in a view, before its filter line types them. Left and Backspace
  // with nothing typed go up a folder, or back from the search.
  function viewKey(event) {
    var key = Util.readingKey(event)
    var target = cursorActive && cursor < keyTargets.length ? keyTargets[cursor] : null
    if (event.key === Qt.Key_Escape) {
      if (view === "voice" && panelSettings.confirmingTalkKey) panelSettings.back()
      else if (query !== "") setQuery("")
      else if (view === "voice") panelSettings.back()
      else showHome(true)
    } else if (Util.editsFilter(event, query)) {
      setQuery(Util.editedFilter(event, query))
    } else if ((event.key === Qt.Key_Backspace || key === Qt.Key_Left) && query === "") {
      if (view === "folder" && folder !== "/") enterFolder(Model.parentFolder(folder))
      else if (view === "voice") panelSettings.back()
      else showHome(true)
    } else if (event.key === Qt.Key_Up) moveInView(-1)
    else if (event.key === Qt.Key_Down) moveInView(1)
    else if (event.key === Qt.Key_PageUp) moveInView(-8)
    else if (event.key === Qt.Key_PageDown) moveInView(8)
    else if (view === "voice" && (event.key === Qt.Key_Home || event.key === Qt.Key_End)) {
      cursorActive = true
      cursor = event.key === Qt.Key_Home ? 0 : Math.max(0, keyTargets.length - 1)
    }
    else if (key === Qt.Key_Right && target && target.kind === "folder") enterFolder(folderMatches[target.index].path)
    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
      if (!event.isAutoRepeat) activate(event.modifiers)
    }
    else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab)
      switchPanel((event.modifiers & Qt.ShiftModifier) || event.key === Qt.Key_Backtab ? -1 : 1)
    else return
    event.accepted = true
  }

  function noticeAction() {
    if (noticeKind === "waiting") openSession(firstWaiting)
    else if (noticeKind === "update") {
      felan.runUpdate()
      close()
    }
  }

  function toggleTile(tile) {
    if (!tile) return
    adding = false
    if (!tile.signedIn) {
      openTile = tile.id
      if (!felan.signingIn) startSignIn(tile.setupId, tile.name)
      return
    }
    openTile = openTile === tile.id ? "" : tile.id
  }

  function toggleAdding() {
    adding = !adding
    if (adding) openTile = ""
  }

  function startSignIn(setupId, name) {
    adding = false
    var tileId = "signin:" + setupId
    openTile = tileId
    felan.startSignIn(setupId, name)
  }

  function cancelSignIn() {
    felan.cancelSignIn()
    openTile = ""
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (!opened) {
    moreOpen = false
    if (voice) voice.hideSettings(root)
  } else {
    moreOpen = false
    nowMs = Date.now()
    view = "home"
    query = ""
    cursorActive = false
    cursor = 0
    adding = false
    if (!felan.signingIn) openTile = ""
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { if (root.opened && panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }
  Component.onDestruction: if (voice) voice.hideSettings(root)

  Timer {
    interval: 30000
    repeat: true
    running: root.opened
    onTriggered: root.nowMs = Date.now()
  }

  // The open folder's subfolders, read only while the picker shows. A model
  // of its own for each folder: one moved on quickly can report the folder it
  // left, or none at all.
  Instantiator {
    model: root.opened && root.view === "folder" && root.folder !== "" ? [root.folder] : []
    delegate: FolderListModel {
      id: folderModel
      required property string modelData
      folder: Model.folderUrl(modelData)
      showFiles: false
      showHidden: true
      showDotAndDotDot: false
      sortCaseSensitive: false
      onStatusChanged: root.readFolder(folderModel, modelData)
      onCountChanged: root.readFolder(folderModel, modelData)
    }
  }


  // Lists scroll under a resting pointer; only a moving one takes the cursor.
  PointerMoveGate {
    id: pointerGate
    referenceItem: panel.loadedContent
  }

  ShellIpc {
    target: root.ipcTarget
    onEnabledChanged: if (!enabled) voiceController.cancel()
    // Object lookup is for sibling monitor widgets; IPC stringifies only the
    // QObject handle. voiceStatus deliberately returns no private content.
    function voiceHost(): var { return root }
    function voiceDown(): void { if (root.voice && !root.voiceLocked) root.voice.down() }
    function voiceUp(): void { if (root.voice) root.voice.up() }
    function voiceStatus(): string {
      return root.voice && root.voice.inCall ? "call" : root.voice && root.voice.active ? "ptt" : "off"
    }
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { felan.refresh(); return "ok" }
    function status(): string { return root.statusLine }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    labelText: root.voice && root.voice.active ? (root.voice.micMuted ? "󰍭" : "󰍬")
      : root.voice && root.voice.error !== "" ? "!" : ""
    tooltipText: root.opened ? "" : root.voice && root.voice.error !== "" ? strings.t("voice.failed")
      : root.voice && (root.voice.active || root.voice.held)
        ? strings.t("voice.modeMic").arg(strings.t(root.voice.phase === "speaking" ? "voice.speaking"
          : root.voice.phase === "connecting" ? "voice.connecting" : root.voice.micMuted ? "voice.muted" : "voice.listening"))
          .arg(strings.t(root.voice.micMuted ? "voice.micOff" : "voice.micOn"))
      : root.statusLine
    iconComponent: Component {
      Item {
        FelanMark {
          x: (parent.width - width) / 2
          y: (parent.height - height) / 2
          size: button.iconSize
          color: root.barIconColor
        }
      }
    }
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) felan.newSession()
      else if (buttonCode === Qt.MiddleButton) felan.refresh()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(720))

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias panelFlick: panelFlick
      property alias filterInput: filterInput
      property alias voiceControls: panelVoice
      property alias voiceSettings: voiceSettings
      property alias menuKeys: moreLayer
      property Item moreTrigger: null
      implicitHeight: Math.max(column.implicitHeight + voiceFooter.height + (voiceFooter.visible ? Style.space(14) : 0),
        root.moreOpen ? moreMenu.y + Math.min(moreMenu.implicitHeight, Style.space(460)) : 0)
      anchors.fill: parent
      // A view's filter line takes the keys, through root.viewKey.
      blocked: root.view === "voice" ? voiceSettings.picking && !voiceSettings.confirmingTalkKey : root.view !== "home"
      onMoveRequested: function(dx, dy) { root.moveKey(dx, dy) }
      onActivateRequested: function(modifiers) { root.activate(modifiers) }
      onCloseRequested: {
        if (root.moreOpen) root.closeMore()
        else if (root.view === "voice") voiceSettings.back()
        else if (root.openTile !== "" && !felan.signingIn) root.openTile = ""
        else if (root.adding) root.adding = false
        else root.close()
      }
      onTabRequested: function(direction) {
        if (root.moreOpen) root.closeMore()
        root.switchPanel(direction)
      }
      onTextKey: function(t, modifiers) {
        if (!root.opened || root.voiceLocked || root.view !== "home") return
        if (t === "," && (modifiers & Qt.ControlModifier)) root.showVoiceSettings()
        else if (root.moreOpen) return
        else if (t === "r" || t === "R") felan.refresh()
        else if (t === "n" || t === "N") root.newSession()
        else if ((t === "f" || t === "F") && !felan.cliMissing) root.showFolders()
        else if (t === "/" && felan.connected) root.showSearch()
      }

      // Stable footer: scrolling sessions, subscriptions or search results
      // never hides End call. The controller outlives this lazy content.
      Item {
        id: voiceFooter
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        visible: root.opened && root.voiceConnected && !!root.voice && !root.voiceLocked
          && (root.view === "home" || root.voice.active || root.voice.error !== "")
        height: visible ? panelVoice.implicitHeight + Style.space(12) : 0

        PanelSeparator { foreground: root.foreground }

        VoiceControls {
          id: panelVoice
          objectName: "panelVoiceControls"
          width: parent.width
          anchors.bottom: parent.bottom
          voice: root.voice
          cursorKind: root.voiceCursorKind
          shortcutEnabled: root.shortcutEnabled
          shortcutLabel: root.shortcutLabel
          onPointAt: function(kind) { root.pointAt(kind) }
          onOpenSession: root.openVoiceSession()
          onUpdateRequested: { felan.runUpdate(); root.close() }
        }
      }

      Flickable {
        id: panelFlick
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: voiceFooter.top
        anchors.bottomMargin: voiceFooter.visible ? Style.space(14) : 0
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(14)

          // ---------- Hero: mark · status · new session, More ----------
          PanelHero {
            id: hero
            visible: root.view === "home"
            width: parent.width
            title: strings.t("title")
            meta: root.statusLine
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconOpacity: felan.connected ? 1 : 0.5
            iconComponent: Component {
              FelanMark {
                size: Style.font.display
                color: root.foreground
              }
            }
            trailingControl: Component {
              Row {
                spacing: Style.space(6)
                HeroButton {
                  glyph: "󰐕"
                  tooltip: strings.t("action.newSession")
                  hasCursor: root.hasKey("new")
                  enabled: !felan.cliMissing
                  onHovered: root.pointAt("new")
                  onClicked: root.newSession()
                }
                HeroButton {
                  glyph: "󰉗"
                  tooltip: strings.t("action.newSessionIn")
                  hasCursor: root.hasKey("newIn")
                  enabled: !felan.cliMissing
                  onHovered: root.pointAt("newIn")
                  onClicked: root.showFolders()
                }
                HeroButton {
                  id: moreButton
                  objectName: "moreButton"
                  glyph: "⋯"
                  tooltip: strings.t("action.more")
                  current: root.moreOpen
                  hasCursor: root.hasKey("more")
                  onHovered: root.pointAt("more")
                  onClicked: root.toggleMore(false)
                  Component.onCompleted: keyCatcher.moreTrigger = moreButton
                }
              }
            }
          }

          // ---------- The one thing that needs you ----------
          Notice {
            visible: root.view === "home" && root.noticeKind !== ""
            width: parent.width
          }

          // A stopped daemon keeps its recovery controls in plain sight.
          Row {
            visible: root.view === "home" && root.stopped
            width: parent.width
            spacing: Style.space(8)
            ActionButton {
              primary: true
              text: strings.t("action.start")
              hasCursor: root.hasKey("start")
              onHovered: root.pointAt("start")
              onClicked: if (root.opened && !root.voiceLocked && root.view === "home" && !root.moreOpen && root.stopped) felan.daemonCommand("start")
            }
            ActionButton {
              text: strings.t("action.logs")
              hasCursor: root.hasKey("logs")
              onHovered: root.pointAt("logs")
              onClicked: if (root.opened && !root.voiceLocked && root.view === "home" && !root.moreOpen && root.stopped) { felan.showLogs(); root.close() }
            }
          }

          // ---------- Sessions ----------
          Column {
            visible: root.view === "home" && felan.connected
            width: parent.width
            spacing: Style.space(6)

            Item {
              width: parent.width
              height: sessionsHeader.implicitHeight
              PanelSectionHeader {
                id: sessionsHeader
                text: strings.t("sessions.title")
                foreground: root.foreground
                fontFamily: root.fontFamily
              }
              TextLink {
                visible: felan.sessions.length > 0
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("action.allSessions")
                hasCursor: root.hasKey("allSessions")
                onHovered: root.pointAt("allSessions")
                onClicked: root.showSearch()
              }
            }

            PlainText {
              visible: felan.loaded && felan.sessions.length === 0
              width: parent.width
              text: strings.t("sessions.none")
              color: root.dim
            }

            Repeater {
              model: felan.sessions.slice(0, 5)
              SessionRow {
                required property var modelData
                required property int index
                width: parent.width
                row: modelData
                rowIndex: index
              }
            }
          }

          // ---------- Weekly limits ----------
          Column {
            visible: root.view === "home" && felan.connected && (felan.tiles.length > 0 || !felan.canReadSubscriptions)
            width: parent.width
            spacing: Style.space(8)

            Item {
              width: parent.width
              height: Math.max(limitsHeader.implicitHeight, addButton.height)
              PanelSectionHeader {
                id: limitsHeader
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("limits.title")
                foreground: root.foreground
                fontFamily: root.fontFamily
              }
              Row {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(6)
                PlainText {
                  anchors.verticalCenter: parent.verticalCenter
                  visible: Model.latestUpdate(felan.tiles) > 0
                  text: strings.t("limits.updated").arg(root.ago(Model.latestUpdate(felan.tiles)))
                  color: root.dim
                  font.pixelSize: Style.font.caption
                }
                PanelActionButton {
                  id: addButton
                  visible: felan.canSignIn && felan.addable.length > 0
                  iconText: root.adding ? "󰅖" : "󰐕"
                  tooltipText: strings.t("limits.add")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  fontSize: Style.font.body
                  hasCursor: root.hasKey("add")
                  onHovered: function(on) { if (on) root.pointAt("add") }
                  onClicked: root.toggleAdding()
                }
              }
            }

            PlainText {
              visible: !felan.canReadSubscriptions
              width: parent.width
              wrapMode: Text.WordWrap
              text: strings.t("limits.unavailable")
              color: root.dim
              font.pixelSize: Style.font.bodySmall
            }

            // Every subscription on one line; a fourth wraps.
            Flow {
              id: tileFlow
              width: parent.width
              spacing: Style.space(8)
              readonly property int perRow: Math.max(1, Math.min(3, felan.tiles.length))
              Repeater {
                model: felan.tiles
                Tile {
                  required property var modelData
                  required property int index
                  width: (tileFlow.width - tileFlow.spacing * (tileFlow.perRow - 1)) / tileFlow.perRow
                  tile: modelData
                  tileIndex: index
                }
              }
            }

            TileDetail {
              visible: root.openTileData !== null
              width: parent.width
              tile: root.openTileData
            }

            AddList {
              visible: root.adding
              width: parent.width
            }
          }

          VoiceSettings {
            id: voiceSettings
            width: parent.width
            visible: root.opened && root.view === "voice" && root.canConfigureVoice
            panel: root
          }

          // ---------- A view: every session to search, or a folder to start in ----------
          // A steady height, so the panel doesn't jump with each letter typed.
          Item {
            visible: root.view === "search" || root.view === "folder"
            width: parent.width
            height: Style.space(460)

            Column {
              id: viewTop
              width: parent.width
              spacing: Style.space(8)

              Item {
                width: parent.width
                height: Math.max(backButton.height, filterInput.implicitHeight)

                PanelActionButton {
                  id: backButton
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  iconText: Commons.I18n.rightToLeft ? "󰁔" : "󰁍"
                  tooltipText: strings.t("action.back")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  fontSize: Style.font.body
                  onClicked: root.showHome(false)
                }

                FilterInput {
                  id: filterInput
                  anchors.left: backButton.right
                  anchors.leftMargin: Style.space(8)
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  keyHandler: viewKeys
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  onTextChanged: if (text !== root.query) root.setQuery(text)

                  Connections {
                    target: root
                    function onQueryChanged() { if (filterInput.text !== root.query) filterInput.text = root.query }
                  }
                }

                PlainText {
                  anchors.fill: filterInput
                  verticalAlignment: Text.AlignVCenter
                  visible: root.query === "" && filterInput.preeditText === ""
                  text: root.view === "folder" ? strings.t("folder.placeholder") : strings.t("search.placeholder")
                  // Faded rather than dim, which darkens and reads as typed on a light theme.
                  opacity: 0.58
                  font.pixelSize: Style.font.title
                }

                Item {
                  id: viewKeys
                  Keys.onPressed: function(event) { root.viewKey(event) }
                }
              }

              // Where the picker is, each folder on the way a step back up.
              // Too long a path loses its start, not the folder you're in.
              Item {
                visible: root.view === "folder"
                width: parent.width
                height: crumbRow.implicitHeight
                clip: true
                Row {
                  id: crumbRow
                  x: Math.min(0, parent.width - implicitWidth)
                  Repeater {
                    model: root.view === "folder" ? root.crumbs : []
                    Row {
                      required property var modelData
                      required property int index
                      PlainText {
                        visible: index > 0 && root.crumbs[index - 1].label !== "/"
                        text: "/"
                        color: root.dim
                        font.pixelSize: Style.font.caption
                      }
                      TextLink {
                        text: modelData.label
                        font.bold: index === root.crumbs.length - 1
                        onClicked: root.enterFolder(modelData.path)
                      }
                    }
                  }
                }
              }

              CursorSurface {
                id: hereRow
                visible: root.view === "folder"
                width: parent.width
                implicitHeight: Style.spacing.popupRowHeight
                foreground: root.foreground
                bordered: true
                hasCursor: root.hasKey("here")

                MouseArea {
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onEntered: root.pointAt("here")
                  onClicked: root.startIn(root.folder)
                }

                RowLayout {
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(8)
                  anchors.rightMargin: Style.space(8)
                  spacing: Style.space(8)
                  PlainText {
                    text: "󰐕"
                    color: root.accent
                  }
                  PlainText {
                    Layout.fillWidth: true
                    text: strings.t("folder.here").arg(root.crumbs.length > 0 ? root.crumbs[root.crumbs.length - 1].label : "")
                    font.bold: true
                  }
                  PlainText {
                    visible: hereRow.hasCursor
                    text: "↵"
                    color: root.dim
                    font.pixelSize: Style.font.caption
                  }
                }
              }
            }

            ListView {
              id: searchList
              visible: root.view === "search"
              anchors.top: viewTop.bottom
              anchors.topMargin: Style.space(8)
              anchors.bottom: searchMore.visible ? searchMore.top : parent.bottom
              width: parent.width
              clip: true
              spacing: Style.space(2)
              boundsBehavior: Flickable.StopAtBounds
              model: root.view === "search" ? root.searchResults.rows : []
              ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
              delegate: SessionRow {
                required property var modelData
                required property int index
                width: searchList.width
                row: modelData
                rowIndex: index
                keyKind: "result"
              }
              onModelChanged: positionViewAtBeginning()

              Connections {
                target: root
                function onCursorChanged() {
                  if (searchList.visible && root.cursor < searchList.count) searchList.positionViewAtIndex(root.cursor, ListView.Contain)
                }
              }
            }

            PlainText {
              visible: root.view === "search" && root.searchResults.total === 0
              anchors.top: viewTop.bottom
              anchors.topMargin: Style.space(12)
              width: parent.width
              wrapMode: Text.WordWrap
              color: root.dim
              text: felan.allLoading ? strings.t("search.loading")
                : felan.allError !== "" ? strings.t("search.failed")
                : root.query !== "" ? strings.t("search.none").arg(Model.clean(root.query, 60))
                : strings.t("sessions.none")
            }

            PlainText {
              id: searchMore
              visible: root.view === "search" && root.searchResults.total > root.searchResults.rows.length
              anchors.bottom: parent.bottom
              width: parent.width
              topPadding: Style.space(6)
              text: strings.tn("search.more", root.searchResults.total)
                .arg(Commons.I18n.formatNumber(root.searchResults.rows.length))
                .arg(Commons.I18n.formatNumber(root.searchResults.total))
              color: root.dim
              font.pixelSize: Style.font.caption
            }

            ListView {
              id: folderList
              visible: root.view === "folder"
              anchors.top: viewTop.bottom
              anchors.topMargin: Style.space(4)
              anchors.bottom: parent.bottom
              width: parent.width
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              model: root.view === "folder" ? root.folderMatches : []
              ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
              delegate: FolderRow {
                required property var modelData
                required property int index
                width: folderList.width
                entry: modelData
                rowIndex: index
              }
              onModelChanged: positionViewAtBeginning()

              Connections {
                target: root
                function onCursorChanged() {
                  if (!folderList.visible) return
                  if (root.cursor === 0) folderList.positionViewAtBeginning()
                  else if (root.cursor - 1 >= 0 && root.cursor - 1 < folderList.count) folderList.positionViewAtIndex(root.cursor - 1, ListView.Contain)
                }
              }
            }

            PlainText {
              visible: root.view === "folder" && root.folderReady && root.folderMatches.length === 0
              anchors.top: viewTop.bottom
              anchors.topMargin: Style.space(12)
              width: parent.width
              wrapMode: Text.WordWrap
              color: root.dim
              text: root.query !== "" ? strings.t("folder.none").arg(Model.clean(root.query, 60)) : strings.t("folder.empty")
            }
          }
        }
      }

      // Like Omarchy's monitor menu, this stays inside the panel's surface,
      // above the scroll area and footer. Dismissal consumes the entire click.
      Item {
        id: moreLayer
        anchors.fill: parent
        visible: root.opened && root.view === "home" && root.moreOpen && !root.voiceLocked
        z: 10
        Keys.onPressed: function(event) {
          if (event.key === Qt.Key_Home || event.key === Qt.Key_End) {
            root.cursor = event.key === Qt.Key_Home ? 0 : Math.max(0, root.keyTargets.length - 1)
            root.cursorActive = true
            pointerGate.reset()
            event.accepted = true
          } else if (event.text && /^[a-z]$/i.test(event.text) && event.text !== "j" && event.text !== "k"
              && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
            for (let i = 1; i <= root.keyTargets.length; i++) {
              var index = ((root.cursorActive ? root.cursor : -1) + i) % root.keyTargets.length
              var kind = root.keyTargets[index].kind
              if (strings.t("action." + kind).toLowerCase().indexOf(event.text.toLowerCase()) === 0) {
                root.pointAt(kind)
                break
              }
            }
            event.accepted = true
          } else event.accepted = false
        }

        MouseArea {
          anchors.fill: parent
          acceptedButtons: Qt.AllButtons
          preventStealing: true
          onPressed: root.closeMore()
          onWheel: function(wheel) { wheel.accepted = true }
        }

        BorderSurface {
          id: moreMenu
          objectName: "moreMenu"
          readonly property point triggerPosition: root.moreOpen && keyCatcher.moreTrigger
            ? keyCatcher.moreTrigger.mapToItem(moreLayer, 0, keyCatcher.moreTrigger.height) : Qt.point(0, hero.height)
          x: Math.max(0, Math.min(triggerPosition.x + (Commons.I18n.rightToLeft ? 0 : (keyCatcher.moreTrigger ? keyCatcher.moreTrigger.width : 0) - width), parent.width - width))
          y: triggerPosition.y + Style.space(4)
          width: Math.min(parent.width, Style.space(300))
          implicitHeight: menuColumn.implicitHeight + contentTopInset + contentBottomInset
          height: Math.min(implicitHeight, Math.max(0, parent.height - y))
          color: Commons.Color.popups.background
          radius: Style.cornerRadius
          borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Style.normalBorderWidth)
          padding: Style.spacing.sm
          Accessible.role: Accessible.PopupMenu
          Accessible.name: strings.t("action.more")

          MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons }

          Flickable {
            id: menuScroll
            x: moreMenu.contentLeftInset
            y: moreMenu.contentTopInset
            width: parent.width - moreMenu.contentLeftInset - moreMenu.contentRightInset
            height: parent.height - moreMenu.contentTopInset - moreMenu.contentBottomInset
            contentWidth: width
            contentHeight: menuColumn.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            interactive: contentHeight > height
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            function revealCursor() {
              if (!root.moreOpen || !root.cursorActive || root.cursor < 0 || root.cursor >= root.keyTargets.length) return
              var rows = { settings: settingsMenuRow, logs: logsMenuRow, restart: restartMenuRow, stop: stopMenuRow }
              var row = rows[root.keyTargets[root.cursor].kind]
              if (!row) return
              contentY = Math.max(0, Math.min(row.y, Math.max(contentY, row.y + row.height - height)))
            }

            Column {
              id: menuColumn
              width: menuScroll.width

              MoreAction {
                id: settingsMenuRow
                objectName: "moreSettings"
                kind: "settings"
                text: strings.t("action.settings")
                enabled: root.canConfigureVoice
                Accessible.name: enabled ? strings.t("action.settingsShortcut") : text

                PlainText {
                  visible: settingsMenuRow.enabled
                  anchors.right: parent.right
                  anchors.rightMargin: Style.spacing.controlPaddingX
                  anchors.verticalCenter: parent.verticalCenter
                  text: "Ctrl+,"
                  color: Util.alpha(Commons.Color.popups.text, 0.7)
                  font.pixelSize: Style.font.caption
                }
              }

              MoreAction {
                id: logsMenuRow
                objectName: "moreLogs"
                kind: "logs"
                text: strings.t("action.logs")
                enabled: !felan.cliMissing
              }

              MoreAction {
                id: restartMenuRow
                objectName: "moreRestart"
                kind: "restart"
                text: strings.t("action.restart")
                enabled: felan.connected && felan.action === ""
              }

              Item {
                width: parent.width
                height: Style.space(8)
                PanelSeparator { anchors.verticalCenter: parent.verticalCenter; foreground: Commons.Color.popups.text }
              }

              MoreAction {
                id: stopMenuRow
                objectName: "moreStop"
                kind: "stop"
                enabled: restartMenuRow.enabled
                Accessible.name: strings.t("action.stop")

                PlainText {
                  anchors.left: parent.left
                  anchors.leftMargin: Style.spacing.controlPaddingX
                  anchors.verticalCenter: parent.verticalCenter
                  text: strings.t("action.stop")
                  color: Commons.Color.urgent
                  font.family: Style.font.family
                }
              }

              PlainText {
                visible: !root.canConfigureVoice
                width: parent.width
                padding: Style.spacing.controlPaddingX
                wrapMode: Text.WordWrap
                elide: Text.ElideNone
                text: !felan.connected || !root.voiceConnected ? strings.t("voice.settingsDisconnected") : strings.t("voice.unsupported")
                color: Util.alpha(Commons.Color.popups.text, 0.75)
                font.pixelSize: Style.font.bodySmall
              }

              Column {
                visible: felan.connected && felan.host !== null
                width: parent.width
                spacing: Style.space(8)

                PanelSeparator { foreground: Commons.Color.popups.text }

                PlainText {
                  width: parent.width
                  leftPadding: Style.spacing.controlPaddingX
                  rightPadding: leftPadding
                  wrapMode: Text.WordWrap
                  elide: Text.ElideNone
                  text: felan.host ? strings.t("daemon.versions").arg(felan.host.felanVersion || "?").arg(felan.host.daemonVersion || "?") : ""
                  color: Util.alpha(Commons.Color.popups.text, 0.75)
                  font.pixelSize: Style.font.bodySmall
                }

                PlainText {
                  width: parent.width
                  leftPadding: Style.spacing.controlPaddingX
                  rightPadding: leftPadding
                  wrapMode: Text.WordWrap
                  elide: Text.ElideNone
                  text: felan.host ? [
                    strings.tn("daemon.sessions", felan.host.sessions).arg(Commons.I18n.formatNumber(felan.host.sessions)),
                    strings.tn("daemon.runs", felan.host.runs).arg(Commons.I18n.formatNumber(felan.host.runs)),
                    strings.tn("daemon.processes", felan.host.processes).arg(Commons.I18n.formatNumber(felan.host.processes))
                  ].join("  ·  ") : ""
                  color: Util.alpha(Commons.Color.popups.text, 0.75)
                  font.pixelSize: Style.font.bodySmall
                }

                Repeater {
                  model: felan.host ? felan.host.setupNeeds : []
                  PlainText {
                    required property string modelData
                    width: parent.width
                    leftPadding: Style.spacing.controlPaddingX
                    rightPadding: leftPadding
                    wrapMode: Text.WordWrap
                    elide: Text.ElideNone
                    text: modelData
                    color: Commons.Color.urgent
                    font.pixelSize: Style.font.bodySmall
                  }
                }
              }
            }

            Connections {
              target: root
              function onMoreOpenChanged() { if (root.moreOpen) menuScroll.contentY = 0 }
              function onCursorChanged() { menuScroll.revealCursor() }
              function onCursorActiveChanged() { menuScroll.revealCursor() }
            }
          }
        }
      }
    }
  }

  // ---- Pieces --------------------------------------------------------------------------

  component MoreAction: PopupMenuRow {
    required property string kind
    opacity: enabled ? 1 : 0.4
    highlighted: root.hasKey(kind)
    Accessible.role: Accessible.MenuItem
    Accessible.name: text
    Accessible.onPressAction: root.activateMore(kind)
    onHoveredChanged: if (hovered) root.pointAt(kind)
    onTriggered: root.activateMore(kind)
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  component HeroButton: Rectangle {
    id: heroButton
    signal clicked()
    signal hovered()
    property string glyph: ""
    property string tooltip: ""
    property bool hasCursor: false
    property bool current: false
    Accessible.role: Accessible.Button
    Accessible.name: tooltip
    Accessible.onPressAction: clicked()
    implicitWidth: Style.space(32)
    implicitHeight: implicitWidth
    radius: Style.cornerRadius
    opacity: enabled ? 1 : 0.4
    color: Util.alpha(Commons.Color.accent, hasCursor || current ? 0.3 : 0.12)
    border.width: hasCursor ? Math.max(1, Style.hoverBorderWidth) : 0
    border.color: Commons.Color.accent

    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: heroButton.glyph
      color: Commons.Color.accent
      font.family: root.fontFamily
      font.pixelSize: Style.font.heading
    }

    MouseArea {
      id: heroMouse
      anchors.fill: parent
      hoverEnabled: true
      enabled: heroButton.enabled
      cursorShape: Qt.PointingHandCursor
      onEntered: heroButton.hovered()
      onClicked: heroButton.clicked()
    }

    PanelToolTip {
      visible: heroMouse.containsMouse
      text: heroButton.tooltip
    }
  }

  component ActionButton: CursorSurface {
    id: action
    signal clicked()
    signal hovered()
    property string text: ""
    property bool primary: false
    foreground: root.foreground
    bordered: true
    current: primary
    opacity: enabled ? 1 : 0.4
    implicitWidth: actionLabel.implicitWidth + Style.spacing.controlPaddingX * 2
    implicitHeight: Style.spacing.controlHeight

    PlainText {
      id: actionLabel
      anchors.centerIn: parent
      text: action.text
      font.pixelSize: Style.font.bodySmall
      font.bold: action.primary
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      enabled: action.enabled
      cursorShape: Qt.PointingHandCursor
      onEntered: action.hovered()
      onClicked: action.clicked()
    }
  }

  component TextLink: Text {
    id: link
    signal clicked()
    signal hovered()
    property bool hasCursor: false
    textFormat: Text.PlainText
    color: hasCursor || linkMouse.containsMouse ? root.foreground : root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    font.underline: hasCursor || linkMouse.containsMouse

    MouseArea {
      id: linkMouse
      anchors.fill: parent
      anchors.margins: -Style.space(4)
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: link.hovered()
      onClicked: link.clicked()
    }
  }

  component Meter: Item {
    property real value: 0
    property color color: root.foreground
    implicitHeight: Math.max(2, Style.space(3))
    Rectangle {
      anchors.fill: parent
      radius: height / 2
      color: root.track
    }
    Rectangle {
      width: parent.width * Math.max(0, Math.min(100, parent.value)) / 100
      height: parent.height
      radius: height / 2
      color: parent.color
    }
  }

  component ProviderLogo: Item {
    id: logo
    property string icon: ""
    property string name: ""
    property real size: Style.font.icon
    readonly property string assets: (Quickshell.env("OMARCHY_PATH") || "/usr/share/omarchy") + "/shell/plugins/agents/assets/"
    // Omarchy ships a dark twin of the marks that are white, for light themes.
    readonly property bool lightSurface: {
      var c = Commons.Color.popups.background
      return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b >= 0.5
    }
    readonly property bool shown: twin.status === Image.Ready || mark.status === Image.Ready
    implicitWidth: size
    implicitHeight: size

    // The light-surface twin where there is one, else the mark itself.
    Image {
      id: twin
      anchors.fill: parent
      visible: status === Image.Ready
      fillMode: Image.PreserveAspectFit
      sourceSize: Qt.size(logo.size * 2, logo.size * 2)
      source: logo.icon !== "" && logo.lightSurface ? "file://" + logo.assets + logo.icon + "-light.svg" : ""
    }
    Image {
      id: mark
      anchors.fill: parent
      visible: status === Image.Ready && twin.status !== Image.Ready
      fillMode: Image.PreserveAspectFit
      sourceSize: Qt.size(logo.size * 2, logo.size * 2)
      source: logo.icon !== "" ? "file://" + logo.assets + logo.icon + ".svg" : ""
    }
    PlainText {
      anchors.centerIn: parent
      visible: !logo.shown
      text: logo.name.charAt(0)
      font.bold: true
      font.pixelSize: logo.size * 0.8
    }
  }

  component Notice: CursorSurface {
    id: notice
    foreground: root.foreground
    bordered: true
    hasCursor: root.hasKey("notice")
    implicitHeight: noticeRow.implicitHeight + Style.spacing.rowPaddingX
    readonly property bool actionable: root.noticeKind === "waiting" || root.noticeKind === "update"

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      enabled: notice.actionable
      cursorShape: Qt.PointingHandCursor
      onEntered: root.pointAt("notice")
      onClicked: root.noticeAction()
    }

    RowLayout {
      id: noticeRow
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(8)

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(2)
        PlainText {
          Layout.fillWidth: true
          wrapMode: Text.WordWrap
          maximumLineCount: 2
          color: root.noticeKind === "error" || root.noticeKind === "waiting" ? root.urgent : root.foreground
          text: root.noticeKind === "waiting" && root.firstWaiting ? strings.t("notice.waiting").arg(root.firstWaiting.title)
            : root.noticeKind === "update" ? strings.t("notice.update").arg(felan.update.latest)
            : root.noticeKind === "install" ? strings.t("notice.notInstalled")
            : felan.actionError
        }
        PlainText {
          Layout.fillWidth: true
          visible: root.noticeKind === "update"
          text: felan.update ? strings.t("notice.updateDetail").arg(felan.update.current) : ""
          color: root.dim
          font.pixelSize: Style.font.caption
        }
      }

      PlainText {
        visible: notice.actionable
        Layout.alignment: Qt.AlignVCenter
        text: root.noticeKind === "update" ? strings.t("action.update") : strings.t("action.answer")
        font.bold: true
        font.pixelSize: Style.font.bodySmall
      }
    }
  }

  component SessionRow: CursorSurface {
    id: sessionRow
    property var row: null
    property int rowIndex: 0
    // "result" in the search, whose rows scroll under a resting pointer.
    property string keyKind: "session"
    foreground: root.foreground
    hasCursor: root.hasKey(keyKind, rowIndex)
    implicitHeight: sessionContent.implicitHeight + Style.space(10)

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: if (sessionRow.keyKind === "session") root.pointAt("session", sessionRow.rowIndex)
      onPositionChanged: function(mouse) {
        if (sessionRow.keyKind !== "session" && pointerGate.moved(sessionRow, mouse)) root.pointAt(sessionRow.keyKind, sessionRow.rowIndex)
      }
      onClicked: root.openSession(sessionRow.row)
    }

    RowLayout {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(8)

      // Filled while something happens in the session, hollow at rest.
      Rectangle {
        Layout.alignment: Qt.AlignTop
        Layout.topMargin: Style.space(5)
        implicitWidth: Style.space(7)
        implicitHeight: implicitWidth
        radius: width / 2
        readonly property bool live: sessionRow.row && sessionRow.row.state !== "idle"
        color: !live ? "transparent" : sessionRow.row.state === "waiting" ? root.urgent : root.foreground
        border.width: live ? 0 : Math.max(1, Style.space(1))
        border.color: root.dim
      }

      ColumnLayout {
        id: sessionContent
        Layout.fillWidth: true
        spacing: Style.space(1)
        PlainText {
          Layout.fillWidth: true
          text: sessionRow.row ? sessionRow.row.title : ""
        }
        PlainText {
          Layout.fillWidth: true
          text: sessionRow.row ? root.sessionMeta(sessionRow.row) : ""
          color: root.dim
          font.pixelSize: Style.font.caption
        }
      }

      PlainText {
        Layout.alignment: Qt.AlignTop
        text: sessionRow.row ? root.sessionStateText(sessionRow.row) : ""
        color: sessionRow.row && sessionRow.row.state === "waiting" ? root.urgent : root.dim
        font.pixelSize: Style.font.caption
        font.bold: sessionRow.row && sessionRow.row.state !== "idle"
      }
    }
  }

  // A subfolder in the picker: click to go in, or + (Shift-click) to start there.
  component FolderRow: CursorSurface {
    id: folderRow
    property var entry: null
    property int rowIndex: 0
    readonly property string name: entry ? Model.clean(entry.name, 120) : ""
    foreground: root.foreground
    hasCursor: root.hasKey("folder", rowIndex)
    implicitHeight: Style.spacing.popupRowHeight

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onPositionChanged: function(mouse) {
        if (pointerGate.moved(folderRow, mouse)) root.pointAt("folder", folderRow.rowIndex)
      }
      onClicked: function(mouse) {
        if (mouse.modifiers & Qt.ShiftModifier) root.startIn(folderRow.entry.path)
        else root.enterFolder(folderRow.entry.path)
      }
    }

    RowLayout {
      anchors.fill: parent
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(4)
      spacing: Style.space(8)
      PlainText {
        text: "󰉋"
        color: root.dim
      }
      PlainText {
        Layout.fillWidth: true
        text: folderRow.name
      }
      PanelActionButton {
        visible: folderRow.hasCursor
        iconText: "󰐕"
        tooltipText: strings.t("folder.startIn").arg(folderRow.name)
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.body
        onClicked: root.startIn(folderRow.entry.path)
      }
      PlainText {
        text: Commons.I18n.rightToLeft ? "󰅁" : "󰅂"
        color: root.dim
      }
    }
  }

  // A subscription at a glance: its mark, the weekly limit as a short meter
  // and a number. One that isn't signed in is an outlined invitation to.
  component Tile: CursorSurface {
    id: tileItem
    property var tile: null
    property int tileIndex: 0
    readonly property bool selected: tile !== null && root.openTile === tile.id
    readonly property bool signingHere: selected && felan.signingIn
    foreground: root.foreground
    bordered: tile !== null && tile.signedIn
    current: selected
    hasCursor: root.hasKey("tile", tileIndex)
    implicitHeight: Style.space(34)

    // Not signed in: a dashed outline, the way an empty slot reads.
    Shape {
      anchors.fill: parent
      visible: tileItem.tile !== null && !tileItem.tile.signedIn
      ShapePath {
        strokeColor: Util.alpha(root.foreground, 0.35)
        strokeWidth: Math.max(1, Style.space(1))
        strokeStyle: ShapePath.DashLine
        dashPattern: [4, 3]
        fillColor: "transparent"
        startX: 0.5; startY: 0.5
        PathLine { x: tileItem.width - 0.5; y: 0.5 }
        PathLine { x: tileItem.width - 0.5; y: tileItem.height - 0.5 }
        PathLine { x: 0.5; y: tileItem.height - 0.5 }
        PathLine { x: 0.5; y: 0.5 }
      }
    }

    MouseArea {
      id: tileMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.pointAt("tile", tileItem.tileIndex)
      onClicked: root.toggleTile(tileItem.tile)
    }

    RowLayout {
      anchors.fill: parent
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(6)
      opacity: tileItem.tile && tileItem.tile.signedIn ? 1 : 0.75

      ProviderLogo {
        Layout.alignment: Qt.AlignVCenter
        icon: tileItem.tile ? tileItem.tile.icon : ""
        name: tileItem.tile ? tileItem.tile.name : ""
        size: Style.font.icon
      }

      // Signed in: a meter and the number. Otherwise what clicking does.
      Meter {
        visible: tileItem.tile !== null && tileItem.tile.signedIn && tileItem.tile.headline !== null
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
        value: tileItem.tile && tileItem.tile.headline ? tileItem.tile.headline.usedPercent : 0
        color: root.toneColor(tileItem.tile ? tileItem.tile.tone : "normal")
      }
      PlainText {
        visible: tileItem.tile !== null && tileItem.tile.signedIn
        Layout.alignment: Qt.AlignVCenter
        Layout.fillWidth: tileItem.tile !== null && tileItem.tile.headline === null
        horizontalAlignment: Text.AlignRight
        font.pixelSize: Style.font.bodySmall
        font.bold: tileItem.tile !== null && tileItem.tile.tone !== "normal"
        color: root.toneColor(tileItem.tile ? tileItem.tile.tone : "normal")
        text: {
          var t = tileItem.tile
          if (!t || !t.headline) return t && t.error ? "!" : "–"
          var value = root.percent(t.headline.usedPercent) + "%"
          return t.escalated ? Model.windowName(t.headline).label + " " + value : value
        }
      }
      PlainText {
        visible: tileItem.tile !== null && !tileItem.tile.signedIn
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignVCenter
        font.pixelSize: Style.font.caption
        color: root.dim
        text: tileItem.signingHere ? strings.t("tile.signingIn") : strings.t("tile.signIn").arg(tileItem.tile ? tileItem.tile.name : "")
      }
    }

    PanelToolTip {
      visible: tileMouse.containsMouse && tileItem.tile !== null && tileItem.tile.headline !== null && !tileItem.selected
      text: tileItem.tile && tileItem.tile.headline
        ? strings.t("tile.tooltip").arg(tileItem.tile.name).arg(root.limitName(tileItem.tile.headline)).arg(root.percent(tileItem.tile.headline.usedPercent))
        : ""
    }
  }

  // Every limit of the open tile, or where its sign-in stands.
  component TileDetail: Rectangle {
    id: detail
    property var tile: null
    readonly property var job: felan.signIn && tile && !tile.signedIn ? felan.signIn.job : null
    radius: Style.cornerRadius
    color: Util.alpha(root.foreground, 0.05)
    implicitHeight: detailColumn.implicitHeight + Style.space(20)

    Column {
      id: detailColumn
      x: Style.space(10)
      y: Style.space(10)
      width: parent.width - Style.space(20)
      spacing: Style.space(8)

      RowLayout {
        width: parent.width
        spacing: Style.space(6)
        ProviderLogo {
          icon: detail.tile ? detail.tile.icon : ""
          name: detail.tile ? detail.tile.name : ""
          size: Style.font.icon
        }
        PlainText {
          text: detail.tile ? detail.tile.name : ""
          font.bold: true
        }
        PlainText {
          visible: detail.tile !== null && !!detail.tile.via
          text: detail.tile && detail.tile.via ? strings.t("limits.via").arg(detail.tile.via) : ""
          color: root.dim
          font.pixelSize: Style.font.caption
        }
        Item { Layout.fillWidth: true }
      }

      // Signed in: every limit.
      Repeater {
        model: detail.tile && detail.tile.signedIn ? detail.tile.windows : []
        Column {
          required property var modelData
          width: detailColumn.width
          spacing: Style.space(4)
          RowLayout {
            width: parent.width
            PlainText {
              Layout.fillWidth: true
              text: root.limitName(modelData)
              color: root.dim
              font.pixelSize: Style.font.bodySmall
            }
            PlainText {
              text: modelData.kind === "extra" ? modelData.label.replace(/^Extra \[[a-z]+\]\s*/, "")
                : strings.t("limit.used").arg(root.percent(modelData.usedPercent))
                  + (modelData.resetAt > 0 ? "  ·  " + strings.t("limit.resets").arg(strings.t("time.in").arg(root.duration(modelData.resetAt - root.nowMs))) : "")
              font.pixelSize: Style.font.bodySmall
              color: root.toneColor(Model.tone(modelData.usedPercent))
            }
          }
          Meter {
            visible: modelData.kind !== "extra"
            width: parent.width
            value: modelData.usedPercent
            color: root.toneColor(Model.tone(modelData.usedPercent))
          }
        }
      }

      PlainText {
        visible: detail.tile !== null && detail.tile.signedIn && detail.tile.windows.length === 0
        width: parent.width
        wrapMode: Text.WordWrap
        text: detail.tile && detail.tile.error ? strings.t("limit.error") : strings.t("limit.noData")
        color: root.dim
        font.pixelSize: Style.font.bodySmall
      }

      // Signing in: where it stands, and the way out.
      PlainText {
        visible: detail.tile !== null && !detail.tile.signedIn
        width: parent.width
        wrapMode: Text.WordWrap
        font.pixelSize: Style.font.bodySmall
        color: felan.signIn && (felan.signIn.error !== "" || (detail.job && detail.job.state === "failed")) ? root.urgent : root.foreground
        text: {
          var name = detail.tile ? detail.tile.name : ""
          if (!felan.signIn) return ""
          if (felan.signIn.error !== "" || (detail.job && (detail.job.state === "failed" || detail.job.state === "cancelled")))
            return strings.t("signin.failed").arg(name) + (detail.job && detail.job.message ? " " + detail.job.message : "")
          if (detail.job && detail.job.state === "completed") return strings.t("signin.done").arg(name)
          return strings.t("signin.browser").arg(name)
        }
      }

      TextField {
        id: pasteField
        visible: detail.job !== null && detail.job.prompt !== null && detail.job.prompt.kind === "input"
        width: parent.width
        placeholderText: strings.t("signin.paste")
        password: detail.job !== null && detail.job.prompt !== null && detail.job.prompt.secret
        foreground: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        onAccepted: {
          if (detail.job && detail.job.prompt) felan.answerSignIn(detail.job.prompt.id, text.trim())
          text = ""
        }
        Keys.onEscapePressed: function(event) { root.cancelSignIn(); event.accepted = true }
      }

      Row {
        visible: detail.tile !== null && !detail.tile.signedIn && felan.signIn !== null
        spacing: Style.space(12)
        TextLink {
          visible: detail.job !== null && detail.job.links.length > 0 && !detail.job.done
          text: strings.t("signin.openPage")
          onClicked: felan.openSignInLink(detail.job.links[0].index)
        }
        TextLink {
          text: felan.signingIn ? strings.t("signin.cancel") : strings.t("signin.close")
          hasCursor: root.hasKey("signinCancel")
          onHovered: root.pointAt("signinCancel")
          onClicked: root.cancelSignIn()
        }
      }
    }
  }

  // Subscriptions to sign in to that have no tile.
  component AddList: Column {
    spacing: Style.space(2)

    PlainText {
      text: strings.t("signin.pick")
      color: root.dim
      font.pixelSize: Style.font.caption
    }

    Repeater {
      model: felan.addable
      CursorSurface {
        id: providerRow
        required property var modelData
        required property int index
        width: parent.width
        implicitHeight: Style.spacing.popupRowHeight
        foreground: root.foreground
        hasCursor: root.hasKey("provider", index)
        PlainText {
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          text: providerRow.modelData.label
        }
        MouseArea {
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onEntered: root.pointAt("provider", providerRow.index)
          onClicked: root.startSignIn(providerRow.modelData.id, providerRow.modelData.label)
        }
      }
    }
  }
}
