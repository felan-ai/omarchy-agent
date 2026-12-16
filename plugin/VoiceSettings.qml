import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Pick in place, within the keyboard panel's surface. The live call footer
// remains available even when browsing a long list of voices or languages.
Column {
  id: root
  required property var panel
  readonly property var voice: panel.voice
  readonly property var talkKey: panel.talkKey
  readonly property var prefs: visible && voice ? voice.preferences : null
  readonly property string problem: voice ? voice.settingsError : ""
  readonly property color foreground: Commons.Color.popups.text
  readonly property color secondary: Util.alpha(foreground, 0.75)
  property string field: ""
  property string pendingTalkKey: ""
  readonly property bool confirmingTalkKey: field === "talkKey" && pendingTalkKey !== ""
  onConfirmingTalkKeyChanged: if (confirmingTalkKey) panel.focusContent(false)
  property int _pickerEpoch: 0
  property int _applyEpoch: -1
  property string _applyingValue: ""
  property var _previousRows: []
  readonly property bool picking: field === "talkKey" || (field !== "" && !!prefs)
  readonly property var currentModel: prefs ? prefs.models.find(function(row) { return row.model === prefs.model }) : null
  spacing: Style.space(10)

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function keyLabel(value) {
    return value === "off" ? strings.t("voice.panelOnly")
      : value === "right-option" ? strings.t("voice.rightOption") : value
  }

  function selectedValue(name) { return name === "talkKey" ? talkKey.value : prefs[name] }

  function talkKeyRow() {
    return { field: "talkKey", label: strings.t("voice.talkKey"), detail: keyLabel(talkKey.value),
      disabled: talkKey.blocked || talkKey.applying }
  }

  function options(name) {
    if (name === "talkKey") return talkKey.choices.map(function(row) {
      return { value: row.value, label: keyLabel(row.value), conflict: row.conflict,
        disabled: row.conflict === "busy" || talkKey.busy || talkKey.blocked,
        detail: row.conflict ? strings.t("voice.talkKeyConflict." + row.conflict) : "" }
    })
    if (name === "model") return prefs.models.map(function(row) {
      return { value: row.model, label: row.label, disabled: !row.available,
        detail: row.available ? "" : row.reason || strings.t("voice.unavailable") }
    })
    if (name === "voice") return [{ value: "", label: strings.t("voice.providerDefault") }].concat(
      (currentModel ? currentModel.voices : []).map(function(id) { return { value: id, label: id } }))
    if (name === "language") return [{ value: "", label: strings.t("voice.auto") }].concat(
      prefs.languages.map(function(row) { return { value: row.id, label: row.label } }))
    return [{ value: "immediate", label: strings.t("voice.immediate") },
      { value: "after-you-speak", label: strings.t("voice.afterSpeech") }]
  }

  readonly property var rows: {
    if (!visible) return []
    if (picking) {
      if (confirmingTalkKey) return [
        { action: "keepDictation", label: strings.t("voice.keepDictation"), disabled: talkKey.applying },
        { action: "replaceDictation", label: strings.t("voice.replaceDictation").arg(keyLabel(pendingTalkKey)),
          disabled: talkKey.busy || talkKey.blocked }
      ]
      const query = panel.query.trim().toLowerCase()
      const choices = options(field).filter(function(row) { return row.label.toLowerCase().indexOf(query) !== -1 })
      const selected = choices.findIndex(function(row) { return row.value === selectedValue(field) })
      if (selected > 0) choices.unshift(choices.splice(selected, 1)[0])
      if (field === "talkKey" && talkKey.error !== "") choices.push({ action: "retryTalkKey", label: strings.t("voice.retryTalkKey") })
      return choices
    }
    if (!prefs) return problem ? [talkKeyRow(), { action: "retrySettings", label: strings.t("voice.retrySettings") }] : [talkKeyRow()]
    var names = []
    if (prefs.models.length > 1) names.push("model")
    if (currentModel && currentModel.voices.length) names.push("voice")
    names.push("language", "updates", "talkKey")
    return names.map(function(name) {
      if (name === "talkKey") return talkKeyRow()
      var current = options(name).find(function(row) { return row.value === selectedValue(name) })
      return { field: name, label: strings.t("voice." + name),
        detail: current ? current.label : prefs[name] }
    })
  }
  onRowsChanged: {
    var previous = _previousRows[panel.cursor]
    _previousRows = rows
    if (visible && !picking && panel.cursorActive && previous && previous.field === "talkKey") {
      const index = rows.findIndex(function(row) { return row.field === "talkKey" })
      if (index >= 0) panel.cursor = index
    }
  }

  function activate(index) {
    var row = rows[index]
    if (!row || row.disabled || !voice || voice.saving) return
    if (!prefs && field !== "talkKey" && row.field !== "talkKey") { voice.showSettings(panel); return }
    if (picking) {
      if (field === "talkKey") {
        if (row.action === "keepDictation") { back(); return }
        if (row.action === "retryTalkKey") { talkKey.list(); return }
        if (row.action === "replaceDictation") { applyTalkKey(pendingTalkKey, true); return }
        if (talkKey.busy || talkKey.blocked) return
        if (row.value === talkKey.value) { back(); return }
        if (row.conflict === "dictation") {
          pendingTalkKey = row.value
          panel.cursor = 0
          panel.cursorActive = true
          return
        }
        applyTalkKey(row.value, false)
        return
      }
      voice.setPreference(field, row.value)
      back()
    } else {
      _pickerEpoch++
      field = row.field
      panel.setQuery("")
      if (field === "talkKey") talkKey.list()
      filter.forceActiveFocus()
    }
  }

  function applyTalkKey(value, replaceDictation) {
    if (talkKey.busy || talkKey.blocked) return
    _applyEpoch = _pickerEpoch
    _applyingValue = value
    talkKey.apply(value, replaceDictation)
  }

  function back() {
    if (!picking) { panel.showHome(true); return }
    if (confirmingTalkKey && !talkKey.applying) {
      const previousValue = pendingTalkKey
      pendingTalkKey = ""
      talkKey.clearError()
      panel.pointAt("preference", rows.findIndex(function(row) { return row.value === previousValue }))
      filter.forceActiveFocus()
      return
    }
    var previous = field
    _pickerEpoch++
    pendingTalkKey = ""
    field = ""
    talkKey.leave()
    panel.setQuery("")
    panel.pointAt("preference", rows.findIndex(function(row) { return row.field === previous }))
    panel.focusContent(false)
  }

  onVisibleChanged: if (!visible) {
    _pickerEpoch++
    pendingTalkKey = ""
    field = ""
    talkKey.leave()
  }
  onPrefsChanged: if (visible && !prefs && field !== "" && field !== "talkKey") {
    field = ""
    pendingTalkKey = ""
    _pickerEpoch++
    talkKey.leave()
    panel.setQuery("")
    panel.focusContent(false)
  }

  Connections {
    target: root.talkKey
    function onApplied(selectedValue) {
      if (root.visible && root.field === "talkKey" && root._applyEpoch === root._pickerEpoch) {
        root.pendingTalkKey = ""
        root.back()
      }
    }
    function onErrorChanged() {
      if (root.visible && root.field === "talkKey" && root._applyEpoch === root._pickerEpoch
          && root.talkKey.error === "dictation") {
        root.pendingTalkKey = root._applyingValue
        root.panel.cursor = 0
        root.panel.cursorActive = true
      }
    }
  }

  RowLayout {
    width: parent.width
    spacing: Style.space(8)
    PanelActionButton {
      iconText: Commons.I18n.rightToLeft ? "󰁔" : "󰁍"
      tooltipText: strings.t("action.back")
      foreground: root.foreground
      fontFamily: Style.font.family
      fontSize: Style.font.body
      onClicked: root.back()
    }
    LabelText {
      Layout.fillWidth: true
      font.pixelSize: Style.font.title
      font.bold: true
      text: root.picking ? strings.t("voice." + root.field) : strings.t("voice.settings")
    }
    LabelText {
      visible: (!!root.voice && root.voice.saving) || root.talkKey.applying
      text: strings.t("voice.saving")
      color: root.secondary
    }
  }

  LabelText {
    objectName: "talkKeyStatus"
    visible: root.field === "talkKey" && !root.talkKey.applying
      && (root.talkKey.busy || root.talkKey.error !== "" || root.talkKey.blocked || root.confirmingTalkKey)
    width: parent.width
    text: root.talkKey.error !== "" ? strings.t("voice.talkKeyError." + root.talkKey.error)
      : root.talkKey.busy ? strings.t("voice.checkingTalkKeys")
      : root.talkKey.blocked ? strings.t("voice.talkKeyIdleHint")
      : strings.t("voice.replaceDictationHint").arg(root.keyLabel(root.pendingTalkKey))
    color: root.talkKey.error !== "" ? Commons.Color.urgent : root.secondary
  }

  LabelText {
    visible: root.field !== "talkKey" && (!root.prefs || root.problem !== "")
    width: parent.width
    text: root.problem || strings.t("voice.loading")
    color: root.problem ? Commons.Color.urgent : root.secondary
  }

  Item {
    visible: root.picking && !root.confirmingTalkKey
    width: parent.width
    height: Style.space(28)
    FilterInput {
      id: filter
      objectName: "voiceFilter"
      anchors.fill: parent
      color: root.foreground
      font.family: Style.font.family
      font.pixelSize: Style.font.body
      Accessible.name: strings.t("voice.filter")
      keyHandler: filterKeys
      onTextChanged: if (root.picking && text !== root.panel.query) root.panel.setQuery(text)
      Connections {
        target: root.panel
        function onQueryChanged() { if (root.picking && filter.text !== root.panel.query) filter.text = root.panel.query }
      }
      onVisibleChanged: if (!visible && !root.confirmingTalkKey) text = ""
    }
    Item { id: filterKeys; Keys.onPressed: function(event) { root.panel.viewKey(event) } }
    LabelText {
      anchors.fill: parent
      verticalAlignment: Text.AlignVCenter
      visible: filter.text === "" && filter.preeditText === ""
      text: strings.t("voice.filter")
      color: root.secondary
    }
  }

  ListView {
    id: list
    visible: count > 0
    width: parent.width
    height: root.picking ? Math.min(Style.space(280), contentHeight) : contentHeight
    clip: true
    interactive: root.picking
    boundsBehavior: Flickable.StopAtBounds
    spacing: Style.space(2)
    model: root.rows
    currentIndex: {
      var target = root.panel.cursorActive ? root.panel.keyTargets[root.panel.cursor] : null
      return target && target.kind === "preference" ? target.index : -1
    }
    highlightMoveDuration: 0
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
    PointerMoveGate { id: gate; referenceItem: list }
    onCurrentIndexChanged: gate.reset()
    delegate: CursorSurface {
      id: item
      required property var modelData
      required property int index
      objectName: modelData.action === "retrySettings" ? "voiceSettings-retry"
        : modelData.action ? "talkKey-" + modelData.action
        : root.picking && root.field === "talkKey" ? "talkKeyChoice-" + modelData.value
        : modelData.field ? "voiceSetting-" + modelData.field : "voiceChoice-" + index
      width: list.width
      height: Math.max(Style.space(36), line.implicitHeight + Style.space(12))
      foreground: root.foreground
      enabled: !modelData.disabled && !!root.voice && !root.voice.saving
      opacity: enabled ? 1 : 0.6
      hasCursor: root.panel.hasKey("preference", index)
      Accessible.role: Accessible.Button
      Accessible.name: modelData.label + (modelData.detail ? ": " + modelData.detail : "")
      Accessible.onPressAction: root.activate(index)
      RowLayout {
        id: line
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(8)
        LabelText {
          Layout.fillWidth: true
          text: item.modelData.label
        }
        LabelText {
          visible: text !== ""
          Layout.maximumWidth: list.width * 0.54
          text: item.modelData.detail || ""
          color: root.secondary
        }
        LabelText {
          color: Commons.Color.accent
          text: root.picking ? (!item.modelData.action && item.modelData.value === root.selectedValue(root.field) ? "✓" : "")
            : Commons.I18n.rightToLeft ? "‹" : "›"
        }
      }
      MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        hoverEnabled: true
        onPositionChanged: function(mouse) { if (gate.moved(item, mouse)) root.panel.pointAt("preference", item.index) }
        onClicked: root.activate(item.index)
      }
    }
  }

  LabelText {
    visible: root.picking && !list.count && !(root.field === "talkKey" && (root.talkKey.busy || root.talkKey.error !== ""))
    width: parent.width
    text: strings.t("voice.noMatches")
  }
  LabelText {
    visible: root.picking && root.field === "language"
    width: parent.width
    text: strings.t("voice.autoHint")
    color: root.secondary
  }
  Column {
    visible: !!root.prefs && !root.picking
    width: parent.width
    spacing: Style.space(8)
    PanelSeparator { foreground: root.foreground }
    Detail { label: strings.t("voice.login"); value: root.prefs ? root.prefs.provider : "" }
    LabelText {
      visible: !!root.voice && (root.voice.active || root.voice.held)
      width: parent.width
      text: strings.t("voice.talkKeyIdleHint")
      color: root.secondary
    }
    LabelText {
      width: parent.width
      color: root.secondary
      text: strings.t("voice.settingsHint")
      font.pixelSize: Style.font.bodySmall
    }
  }

  component Detail: RowLayout {
    required property string label
    required property string value
    width: parent.width
    LabelText { text: parent.label; Layout.fillWidth: true }
    LabelText { text: parent.value; color: root.secondary; Layout.maximumWidth: parent.width * 0.6 }
  }
  component LabelText: Text {
    textFormat: Text.PlainText
    wrapMode: Text.Wrap
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    color: root.foreground
  }
}
