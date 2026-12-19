import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Bar pill: the panel owns all state (config, quotes, rotation) and exposes
// the current ticker line as `label`; this widget only renders and routes
// clicks. Left opens the table, middle refreshes, right / scroll steps
// through the watchlist.
BarWidget {
  id: root
  moduleName: "tzunami.tickers"

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  function refresh() {
    if (panelLoader.item && panelLoader.item.refresh) panelLoader.item.refresh()
  }

  function togglePanel() {
    if (panelLoader.item && panelLoader.item.toggle) panelLoader.item.toggle()
  }

  function step(delta) {
    if (panelLoader.item && panelLoader.item.step) panelLoader.item.step(delta)
  }

  // Shape contract for shell.summon/hide/toggle routing (the bar requires
  // open/close/opened on the bar-widget root).
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false

  function open() {
    if (panelLoader.item && panelLoader.item.openFromHotkey) panelLoader.item.openFromHotkey()
  }

  function close() {
    if (panelLoader.item && panelLoader.item.close) panelLoader.item.close()
  }

  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false

  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.vertical
      ? "󰄨"
      : (panelLoader.item && panelLoader.item.label ? panelLoader.item.label : "󰄨")
    horizontalMargin: 8.75
    // The button still sizes itself from `text`, but the line is drawn by
    // `parts` below so the price can take its own color.
    labelVisible: !parts.visible
    verticalPadding: 8.75

    onPressed: function(b) {
      if (b === Qt.MiddleButton) root.refresh()
      else if (b === Qt.RightButton) root.step(1)
      else root.togglePanel()
    }

    onWheelMoved: function(delta) { root.step(delta > 0 ? -1 : 1) }

    FontMetrics {
      id: partsMetrics
      font.family: button.fontFamily
      font.pixelSize: button.fontSize
    }

    // Same font, placement and press give as WidgetButton's own label; only
    // the price is tinted green/red when "Color by change" is on.
    Row {
      id: parts
      readonly property var value: panelLoader.item ? panelLoader.item.labelParts : null
      readonly property color tint: panelLoader.item ? panelLoader.item.labelColor : "transparent"
      visible: !root.vertical && !!value && (value.head + value.price + value.tail) !== ""
      anchors.centerIn: parent
      anchors.verticalCenterOffset: (partsMetrics.descent - partsMetrics.ascent + partsMetrics.tightBoundingRect("0").height) / 2
      scale: button.pressScale

      Text {
        textFormat: Text.PlainText
        text: parts.value ? parts.value.head : ""
        color: button.foreground
        font.family: button.fontFamily
        font.pixelSize: button.fontSize
        renderType: Text.NativeRendering
      }
      Text {
        textFormat: Text.PlainText
        text: parts.value ? parts.value.price : ""
        color: parts.tint.a > 0 ? parts.tint : button.foreground
        font.family: button.fontFamily
        font.pixelSize: button.fontSize
        renderType: Text.NativeRendering
      }
      Text {
        textFormat: Text.PlainText
        text: parts.value ? parts.value.tail : ""
        color: button.foreground
        font.family: button.fontFamily
        font.pixelSize: button.fontSize
        renderType: Text.NativeRendering
      }
    }
  }
}
