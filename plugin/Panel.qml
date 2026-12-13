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
  property bool daemonShown: false
  property bool adding: false
  property bool cursorActive: false
  property int cursor: 0

  // "home", or what takes the whole panel: "search" through every session, or
  // "folder" to pick where a new session starts.
  property string view: "home"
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

  readonly property color barIconColor: felan.barState === "off" ? Qt.darker(barForeground, 1.55)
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
    if (view === "search") {
      for (var r = 0; r < searchResults.rows.length; r++) t.push({ kind: "result", index: r })
      return t
    }
    if (view === "folder") {
      t.push({ kind: "here" })
      for (var f = 0; f < folderMatches.length; f++) t.push({ kind: "folder", index: f })
      return t
    }
    t.push({ kind: "new" }, { kind: "newIn" }, { kind: "daemon" })
    if (noticeKind === "waiting" || noticeKind === "update") t.push({ kind: "notice" })
    if (daemonShown || stopped) {
      if (stopped) t.push({ kind: "start" })
      else {
        t.push({ kind: "restart" })
        t.push({ kind: "stop" })
      }
      t.push({ kind: "logs" })
    }
    if (felan.connected) {
      var shown = Math.min(5, felan.sessions.length)
      for (var i = 0; i < shown; i++) t.push({ kind: "session", index: i })
      if (felan.sessions.length > 0) t.push({ kind: "allSessions" })
      for (var j = 0; j < felan.tiles.length; j++) t.push({ kind: "tile", index: j })
      if (felan.addable.length > 0 && felan.canSignIn) t.push({ kind: "add" })
      if (adding) for (var k = 0; k < felan.addable.length; k++) t.push({ kind: "provider", index: k })
      if (openTileData && felan.signIn) t.push({ kind: "signinCancel" })
    }
    return t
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
    if (!cursorActive || cursor >= keyTargets.length) return
    var target = keyTargets[cursor]
    switch (target.kind) {
    case "new": if (!felan.cliMissing) newSession(); break
    case "newIn": if (!felan.cliMissing) showFolders(); break
    case "daemon": daemonShown = !daemonShown; break
    case "notice": noticeAction(); break
    case "start": felan.daemonCommand("start"); break
    case "restart": felan.daemonCommand("restart"); break
    case "stop": felan.daemonCommand("stop"); break
    case "logs": felan.showLogs(); break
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

  // Back from a view; from the keyboard, the cursor lands where it left.
  function showHome(keyboard) {
    var from = view
    view = "home"
    query = ""
    cursorActive = false
    cursor = 0
    if (keyboard) pointAt(from === "search" ? "allSessions" : "newIn")
    if (panelFlick) panelFlick.contentY = 0
    focusContent(false)
  }

  function focusContent(filter) {
    Qt.callLater(function() {
      var content = panel.loadedContent
      if (!content) return
      if (filter) content.filterInput.forceActiveFocus()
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
      if (query !== "") setQuery("")
      else showHome(true)
    } else if (Util.editsFilter(event, query)) {
      setQuery(Util.editedFilter(event, query))
    } else if ((event.key === Qt.Key_Backspace || key === Qt.Key_Left) && query === "") {
      if (view === "folder" && folder !== "/") enterFolder(Model.parentFolder(folder))
      else showHome(true)
    } else if (event.key === Qt.Key_Up) moveInView(-1)
    else if (event.key === Qt.Key_Down) moveInView(1)
    else if (event.key === Qt.Key_PageUp) moveInView(-8)
    else if (event.key === Qt.Key_PageDown) moveInView(8)
    else if (key === Qt.Key_Right && target && target.kind === "folder") enterFolder(folderMatches[target.index].path)
    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) activate(event.modifiers)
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

  onOpenedChanged: if (opened) {
    nowMs = Date.now()
    view = "home"
    query = ""
    cursorActive = false
    cursor = 0
    adding = false
    if (!felan.signingIn) openTile = ""
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }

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
    tooltipText: root.opened ? "" : root.statusLine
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
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      // A view's filter line takes the keys, through root.viewKey.
      blocked: root.view !== "home"
      onMoveRequested: function(dx, dy) { root.moveKey(dx, dy) }
      onActivateRequested: function(modifiers) { root.activate(modifiers) }
      onCloseRequested: {
        if (root.openTile !== "" && !felan.signingIn) root.openTile = ""
        else if (root.adding) root.adding = false
        else root.close()
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") felan.refresh()
        else if (t === "n" || t === "N") root.newSession()
        else if ((t === "f" || t === "F") && !felan.cliMissing) root.showFolders()
        else if (t === "/" && felan.connected) root.showSearch()
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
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

          // ---------- Hero: mark · status · new session, daemon ----------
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
                  glyph: "󰇘"
                  tooltip: strings.t("action.daemon")
                  current: root.daemonShown
                  hasCursor: root.hasKey("daemon")
                  onHovered: root.pointAt("daemon")
                  onClicked: root.daemonShown = !root.daemonShown
                }
              }
            }
          }

          // ---------- The one thing that needs you ----------
          Notice {
            visible: root.view === "home" && root.noticeKind !== ""
            width: parent.width
          }

          // ---------- Daemon: versions, counts, controls ----------
          Column {
            visible: root.view === "home" && (root.daemonShown || root.stopped)
            width: parent.width
            spacing: Style.space(8)

            PlainText {
              visible: felan.connected && felan.host !== null
              width: parent.width
              text: felan.host ? strings.t("daemon.versions").arg(felan.host.felanVersion || "?").arg(felan.host.daemonVersion || "?") : ""
              color: root.dim
              font.pixelSize: Style.font.bodySmall
            }

            PlainText {
              visible: felan.connected && felan.host !== null
              width: parent.width
              wrapMode: Text.WordWrap
              text: felan.host ? [
                strings.tn("daemon.sessions", felan.host.sessions).arg(Commons.I18n.formatNumber(felan.host.sessions)),
                strings.tn("daemon.runs", felan.host.runs).arg(Commons.I18n.formatNumber(felan.host.runs)),
                strings.tn("daemon.processes", felan.host.processes).arg(Commons.I18n.formatNumber(felan.host.processes))
              ].join("  ·  ") : ""
              color: root.dim
              font.pixelSize: Style.font.bodySmall
            }

            Repeater {
              model: felan.host ? felan.host.setupNeeds : []
              PlainText {
                required property string modelData
                width: parent.width
                wrapMode: Text.WordWrap
                text: modelData
                color: root.urgent
                font.pixelSize: Style.font.bodySmall
              }
            }

            Row {
              spacing: Style.space(8)
              ActionButton {
                visible: root.stopped
                primary: true
                text: strings.t("action.start")
                hasCursor: root.hasKey("start")
                onHovered: root.pointAt("start")
                onClicked: felan.daemonCommand("start")
              }
              ActionButton {
                visible: !root.stopped
                enabled: felan.connected && felan.action === ""
                text: strings.t("action.restart")
                hasCursor: root.hasKey("restart")
                onHovered: root.pointAt("restart")
                onClicked: felan.daemonCommand("restart")
              }
              ActionButton {
                visible: !root.stopped
                enabled: felan.connected && felan.action === ""
                text: strings.t("action.stop")
                hasCursor: root.hasKey("stop")
                onHovered: root.pointAt("stop")
                onClicked: felan.daemonCommand("stop")
              }
              ActionButton {
                text: strings.t("action.logs")
                hasCursor: root.hasKey("logs")
                onHovered: root.pointAt("logs")
                onClicked: { felan.showLogs(); root.close() }
              }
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

          // ---------- A view: every session to search, or a folder to start in ----------
          // A steady height, so the panel doesn't jump with each letter typed.
          Item {
            visible: root.view !== "home"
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
                  else if (root.cursor - 1 < folderList.count) folderList.positionViewAtIndex(root.cursor - 1, ListView.Contain)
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
    }
  }

  // ---- Pieces --------------------------------------------------------------------------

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
