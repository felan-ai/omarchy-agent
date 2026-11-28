import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Felan in the Omarchy bar: one icon that says whether a session needs you,
// and a panel with the daemon's state, its sessions, and the weekly limits of
// every subscription, each opening to all of its limits.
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
    var t = [{ kind: "new" }, { kind: "daemon" }]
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

  function activate() {
    if (!cursorActive || cursor >= keyTargets.length) return
    var target = keyTargets[cursor]
    switch (target.kind) {
    case "new": newSession(); break
    case "daemon": daemonShown = !daemonShown; break
    case "notice": noticeAction(); break
    case "start": felan.daemonCommand("start"); break
    case "restart": felan.daemonCommand("restart"); break
    case "stop": felan.daemonCommand("stop"); break
    case "logs": felan.showLogs(); break
    case "session": openSession(felan.sessions[target.index]); break
    case "allSessions": allSessions(); break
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

  function allSessions() {
    Quickshell.execDetached(["omarchy-launch-tui", "--app-id=org.omarchy.agent", felan.felanCommand, "--resume"])
    close()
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
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { root.moveKey(dx, dy) }
      onActivateRequested: root.activate()
      onCloseRequested: {
        if (root.openTile !== "" && !felan.signingIn) root.openTile = ""
        else if (root.adding) root.adding = false
        else root.close()
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") felan.refresh()
        else if (t === "n" || t === "N") root.newSession()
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
            visible: root.noticeKind !== ""
            width: parent.width
          }

          // ---------- Daemon: versions, counts, controls ----------
          Column {
            visible: root.daemonShown || root.stopped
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
            visible: felan.connected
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
                onClicked: root.allSessions()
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
            visible: felan.connected && (felan.tiles.length > 0 || !felan.canReadSubscriptions)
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
    foreground: root.foreground
    hasCursor: root.hasKey("session", rowIndex)
    implicitHeight: sessionContent.implicitHeight + Style.space(10)

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.pointAt("session", sessionRow.rowIndex)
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
