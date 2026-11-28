import QtQuick

// Stands in for qs.Ui's KeyboardPanel in the harness. The real one is a layer
// shell window, which needs a compositor; here the panel's content lives in a
// plain Item under the bar button. Same properties, lazy content and sizing
// helpers the widget uses, nothing else.
Item {
  id: root

  required property Item anchorItem
  required property QtObject bar
  property var owner: null
  property bool open: false
  property bool centerOnBar: false
  property Item focusTarget: null
  property int contentWidth: 280
  property int contentHeight: 200
  property Component content: null
  property bool contentRequested: false
  readonly property Item loadedContent: loader.item
  readonly property real loadedContentHeight: loader.item ? loader.item.implicitHeight : 0

  y: anchorItem.height + 8
  width: contentWidth
  height: contentHeight
  visible: open

  function ensureContent() {
    if (content) contentRequested = true
    return loader.item
  }
  function fittedContentWidth(width, cap) {
    var desired = Math.max(1, Number(width) || 1)
    return Math.round(cap !== undefined && Number(cap) > 0 ? Math.min(desired, Number(cap)) : desired)
  }
  function fittedContentHeight(implicitHeight, cap) {
    var desired = Math.max(1, Number(implicitHeight) || 1)
    return Math.round(cap !== undefined && Number(cap) > 0 ? Math.min(desired, Number(cap)) : desired)
  }

  Loader {
    id: loader
    anchors.fill: parent
    active: root.open || root.contentRequested
    sourceComponent: root.content
  }
}
