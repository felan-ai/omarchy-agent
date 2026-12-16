import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import QtQuick.Window
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Only the panel presents captions and controls. The controller outlives it.
Item {
  id: root

  required property var voice
  property string cursorKind: ""
  property bool shortcutEnabled: false
  property string shortcutLabel: ""
  signal pointAt(string kind)
  signal openSession()
  signal updateRequested()

  implicitWidth: Style.space(344)
  implicitHeight: content.implicitHeight

  readonly property color foreground: Commons.Color.popups.text
  readonly property color secondary: Util.alpha(foreground, 0.75)
  readonly property bool supported: !!voice && !!voice.supported
  readonly property string errorText: boundedText(voice ? voice.error : "", 360)
  readonly property bool hasError: errorText !== ""
  readonly property bool live: supported && !hasError && !!voice.active
  readonly property bool idle: supported && !hasError && !live
  readonly property bool inCall: live && !!voice.inCall
  readonly property bool held: live && !!voice.held
  readonly property bool canHold: idle || (live && !inCall && !held && voice.micMuted && voice.phase !== "connecting")
  readonly property string sessionTitle: boundedText(voice ? voice.title : "", 160)
  readonly property bool hasSession: live && typeof voice.focus === "string" && voice.focus !== ""
  readonly property var recentCaptions: captionRows(voice ? voice.captions : [])

  // Reading order for a host panel's roving keyboard cursor. Hidden actions
  // cannot be invoked through a stale cursor after the view changes.
  readonly property var actions: {
    if (!visible || !enabled) return []
    if (!supported) return ["voiceUpdate"]
    if (hasError) return ["voiceDismiss", "voiceRetry"]
    if (!live) return ["voiceStart"]
    var targets = []
    if (hasSession) targets.push("voiceSession")
    targets.push(inCall ? "voiceEnd" : "voiceDismiss")
    return targets
  }

  readonly property string phaseText: {
    if (!live) return ""
    switch (voice.phase) {
    case "connecting": return strings.t("voice.connecting")
    case "listening": return strings.t(voice.micMuted ? "voice.muted" : "voice.listening")
    case "speaking": return strings.t("voice.speaking")
    default: return strings.t("voice.ready")
    }
  }
  readonly property string micText: live && !voice.micMuted
    ? strings.t("voice.micOn") : strings.t("voice.micOff")
  readonly property string modeText: inCall ? strings.t("voice.call") : strings.t("voice.pushToTalk")
  readonly property string hintText: inCall ? (recentCaptions.length ? "" : strings.t("voice.callHint"))
    : held ? strings.t("voice.release") : shortcutEnabled ? strings.t("voice.warmHint").arg(shortcutLabel) : ""

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  LayoutMirroring.enabled: Commons.I18n.rightToLeft
  LayoutMirroring.childrenInherit: true

  function boundedText(value, limit) {
    if (typeof value !== "string") return ""
    var text = value.slice(0, limit + 1).replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, "").replace(/\s+/g, " ").trim()
    return text.length > limit ? text.slice(0, limit - 1) + "…" : text
  }

  function captionRows(value) {
    if (!Array.isArray(value)) return []
    var rows = []
    for (var i = Math.max(0, value.length - 24); i < value.length; i++) {
      var row = value[i]
      if (!row || typeof row.speaker !== "string" || row.speaker.length > 12) continue
      var speaker = row.speaker.toLowerCase()
      if (speaker === "you" || speaker === "user") speaker = "user"
      else if (speaker === "felan" || speaker === "assistant") speaker = "felan"
      else if (speaker !== "action") continue
      var text = boundedText(row.text, 400)
      if (text !== "") rows.push({ speaker: speaker, text: text })
    }
    return rows.slice(-4)
  }

  function speakerText(speaker) {
    return strings.t("voice.speaker." + speaker)
  }

  function activate(kind) {
    if (actions.indexOf(kind) < 0) return
    cancelPointer()
    switch (kind) {
    case "voiceStart": voice.startCall(); break
    case "voiceEnd": voice.end(); break
    case "voiceDismiss": voice.dismiss(); break
    case "voiceRetry": voice.retry(); break
    case "voiceSession": root.openSession(); break
    case "voiceUpdate": root.updateRequested(); break
    }
  }

  // This capture lives outside the idle/live subtrees. Freezing its geometry
  // keeps the mouse grab alive when down() changes the visible controls.
  property var _pointerVoice: null
  property rect _holdRect: Qt.rect(0, 0, 0, 0)

  function beginPointer() {
    if (!canHold || voice.held || _pointerVoice) return
    var origin = holdButton.mapToItem(root, 0, 0)
    _holdRect = Qt.rect(origin.x, origin.y, holdButton.width, holdButton.height)
    _pointerVoice = voice
    root.pointAt("voiceHold")
    _pointerVoice.down()
  }

  function releasePointer() {
    var target = _pointerVoice
    _pointerVoice = null
    if (target) target.up()
  }

  function cancelPointer() {
    var target = _pointerVoice
    _pointerVoice = null
    if (target) target.cancel()
  }

  onVisibleChanged: if (!visible) cancelPointer()
  onEnabledChanged: if (!enabled) cancelPointer()
  onVoiceChanged: cancelPointer()
  onSupportedChanged: if (!supported) cancelPointer()
  onHasErrorChanged: if (hasError) cancelPointer()
  Component.onDestruction: cancelPointer()

  Connections {
    target: root.Window.window
    function onVisibleChanged() {
      if (!root.Window.window.visible) root.cancelPointer()
    }
    function onActiveChanged() {
      if (!root.Window.window.active) root.cancelPointer()
    }
  }

  Column {
    id: content
    width: root.width
    spacing: Style.space(8)

    RowLayout {
      visible: root.canHold
      width: parent.width
      spacing: Style.space(8)

      VoiceButton {
        kind: "voiceStart"
        visible: root.idle
        text: strings.t("voice.start")
        help: root.shortcutEnabled ? strings.t("voice.callShortcut").arg(root.shortcutLabel) : ""
        primary: true
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        Layout.preferredWidth: Style.space(112)
        Layout.preferredHeight: Style.space(48)
      }
      VoiceButton {
        id: holdButton
        kind: "voiceHold"
        text: root.shortcutEnabled ? strings.t("voice.holdShortcut").arg(root.shortcutLabel) : strings.t("voice.hold")
        help: root.shortcutEnabled ? strings.t("voice.holdShortcutHelp").arg(root.shortcutLabel) : strings.t("voice.holdHelp")
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        Layout.preferredWidth: Style.space(176)
        Layout.preferredHeight: Style.space(48)
      }
    }

    Column {
      visible: root.live
      width: parent.width
      spacing: Style.space(8)

      RowLayout {
        width: parent.width
        spacing: Style.space(8)

        PlainText {
          text: root.voice && !root.voice.micMuted ? "󰍬" : "󰍭"
          color: root.voice && !root.voice.micMuted ? Commons.Color.accent : root.secondary
          font.pixelSize: Style.font.display
          Accessible.ignored: true
        }

        Column {
          Layout.fillWidth: true
          Layout.minimumWidth: 0
          spacing: Style.space(4)

          PlainText {
            objectName: "voicePhase"
            width: parent.width
            text: root.phaseText
            font.bold: true
            Accessible.role: Accessible.StaticText
            Accessible.name: text
          }
          PlainText {
            objectName: "voiceMicState"
            width: parent.width
            text: strings.t("voice.modeMic").arg(root.modeText).arg(root.micText)
            color: root.secondary
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.Wrap
          }
        }

        VoiceButton {
          kind: root.inCall ? "voiceEnd" : "voiceDismiss"
          text: root.inCall ? strings.t("voice.end") : strings.t("voice.dismiss")
          help: root.inCall ? (root.shortcutEnabled ? strings.t("voice.callShortcut").arg(root.shortcutLabel)
            : strings.t("voice.endHelp")) : strings.t("voice.dismissHelp")
          destructive: root.inCall
          Layout.preferredWidth: Math.max(Style.space(60), implicitWidth)
        }
      }

      VoiceButton {
        kind: "voiceSession"
        visible: root.hasSession
        width: parent.width
        text: strings.t("voice.session").arg(root.sessionTitle || strings.t("voice.untitledSession"))
        help: strings.t("voice.sessionHelp")
        link: true
      }

      PlainText {
        visible: text !== ""
        width: parent.width
        text: root.hintText
        color: root.secondary
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.Wrap
      }

      Flickable {
        id: captions
        objectName: "voiceCaptions"
        visible: root.recentCaptions.length > 0
        width: parent.width
        height: Math.min(captionColumn.implicitHeight, Style.space(112))
        contentWidth: width
        contentHeight: captionColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        activeFocusOnTab: true
        Accessible.role: Accessible.Pane
        Accessible.name: strings.t("voice.captions")
        onContentHeightChanged: Qt.callLater(scrollToRecent)
        onHeightChanged: Qt.callLater(scrollToRecent)

        function scrollToRecent() { contentY = Math.max(0, contentHeight - height) }
        Keys.onPressed: function(event) {
          switch (event.key) {
          case Qt.Key_Up: contentY = Math.max(0, contentY - Style.space(24)); break
          case Qt.Key_Down: contentY = Math.min(Math.max(0, contentHeight - height), contentY + Style.space(24)); break
          case Qt.Key_Home: contentY = 0; break
          case Qt.Key_End: scrollToRecent(); break
          default: return
          }
          event.accepted = true
        }

        Controls.ScrollBar.vertical: Controls.ScrollBar { policy: Controls.ScrollBar.AsNeeded }

        Rectangle {
          y: captions.contentY
          width: captions.width
          height: captions.height
          z: 1
          visible: captions.activeFocus
          color: "transparent"
          border.width: Math.max(1, Style.space(2))
          border.color: Commons.Color.accent
        }

        Column {
          id: captionColumn
          width: Math.max(0, captions.width - Style.space(12))
          spacing: Style.space(6)

          Repeater {
            model: root.recentCaptions
            delegate: Column {
              required property var modelData
              width: captionColumn.width
              spacing: Style.space(2)
              Accessible.role: Accessible.StaticText
              Accessible.name: strings.t("voice.caption").arg(root.speakerText(modelData.speaker)).arg(modelData.text)

              PlainText {
                width: parent.width
                text: root.speakerText(parent.modelData.speaker)
                font.pixelSize: Style.font.bodySmall
                font.bold: true
                color: parent.modelData.speaker === "felan" ? Commons.Color.accent : root.secondary
                Accessible.ignored: true
              }
              PlainText {
                width: parent.width
                text: parent.modelData.text
                color: parent.modelData.speaker === "action" ? root.secondary : root.foreground
                wrapMode: Text.Wrap
                Accessible.ignored: true
              }
            }
          }
        }
      }
    }

    Column {
      visible: !root.supported || root.hasError
      width: parent.width
      spacing: Style.space(8)

      RowLayout {
        width: parent.width
        spacing: Style.space(8)

        PlainText {
          Layout.fillWidth: true
          Layout.minimumWidth: 0
          text: root.supported ? strings.t("voice.failed") : strings.t("voice.unsupported")
          font.bold: true
          wrapMode: Text.Wrap
          Accessible.role: Accessible.StaticText
          Accessible.name: text
        }
        VoiceButton {
          visible: root.supported
          kind: "voiceDismiss"
          text: strings.t("voice.dismiss")
          help: strings.t("voice.dismissHelp")
        }
      }

      PlainText {
        objectName: "voiceProblem"
        width: parent.width
        text: root.supported ? root.errorText : strings.t("voice.updateHint")
        color: root.supported ? Commons.Color.urgent : root.secondary
        wrapMode: Text.Wrap
      }
      VoiceButton {
        kind: root.supported ? "voiceRetry" : "voiceUpdate"
        width: parent.width
        text: root.supported ? strings.t("voice.retry") : strings.t("voice.update")
        primary: true
      }
    }
  }

  MouseArea {
    id: holdPointer
    objectName: "voiceHoldPointer"
    x: root._pointerVoice ? root._holdRect.x : holdButton.parent.x + holdButton.x
    y: root._pointerVoice ? root._holdRect.y : holdButton.parent.y + holdButton.y
    width: root._pointerVoice ? root._holdRect.width : holdButton.width
    height: root._pointerVoice ? root._holdRect.height : holdButton.height
    visible: root.canHold || root._pointerVoice !== null
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton
    cursorShape: Qt.PointingHandCursor
    preventStealing: true
    onEntered: if (root.canHold) root.pointAt("voiceHold")
    onPressed: root.beginPointer()
    onReleased: root.releasePointer()
    onCanceled: root.cancelPointer()
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  component VoiceButton: Controls.AbstractButton {
    id: button
    required property string kind
    property string help: ""
    property bool primary: false
    property bool destructive: false
    property bool link: false
    readonly property bool hasCursor: root.cursorKind === kind || visualFocus
    objectName: kind
    implicitWidth: label.implicitWidth + Style.space(20)
    implicitHeight: Math.max(Style.space(32), label.implicitHeight + Style.space(12))
    // Hold has no one-shot keyboard action; real shortcut edges belong to voice.
    focusPolicy: kind === "voiceHold" ? Qt.NoFocus : Qt.TabFocus
    padding: Style.space(8)
    hoverEnabled: true
    Accessible.name: text
    Accessible.description: help
    onHoveredChanged: if (hovered) root.pointAt(kind)
    onActiveFocusChanged: if (activeFocus) root.pointAt(kind)
    onClicked: root.activate(kind)
    Keys.onPressed: function(event) {
      if (event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter) return
      event.accepted = true
      if (!event.isAutoRepeat) root.activate(kind)
    }

    contentItem: PlainText {
      id: label
      text: button.text
      color: button.primary || button.destructive ? Commons.Color.background
        : button.link ? root.secondary : root.foreground
      horizontalAlignment: button.link ? Text.AlignLeft : Text.AlignHCenter
      verticalAlignment: Text.AlignVCenter
      font.bold: button.primary
      font.pixelSize: Style.font.bodySmall
      font.underline: button.link && (button.hovered || button.hasCursor)
      wrapMode: button.link ? Text.NoWrap : Text.Wrap
    }
    background: CursorSurface {
      foreground: root.foreground
      hasCursor: button.hasCursor || button.hovered
      bordered: !button.link
      color: button.primary ? Commons.Color.accent
        : button.destructive ? Commons.Color.urgent
        : button.down || (button.kind === "voiceHold" && root._pointerVoice !== null)
          ? Style.pressedFillFor(root.foreground, Commons.Color.accent)
        : hasCursor ? Style.hoverFillFor(root.foreground, Commons.Color.accent) : "transparent"

      Rectangle {
        anchors.fill: parent
        anchors.margins: -Style.space(2)
        color: "transparent"
        border.width: button.hasCursor ? Math.max(1, Style.space(2)) : 0
        border.color: Commons.Color.accent
        radius: Style.cornerRadius
      }
    }
    HoverHandler { cursorShape: Qt.PointingHandCursor }
    PanelToolTip {
      visible: button.hovered && (button.help !== "" || label.truncated)
      text: label.truncated || button.help === "" ? button.text : button.help
      width: Math.min(implicitWidth, root.width)
    }
  }
}
