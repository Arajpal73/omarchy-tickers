import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "Model.js" as Model

// Price table popup + all ticker state. The watchlist and display units live
// in ~/.config/omarchy/tickers.json (hand-editable, watched for changes);
// quotes come from Yahoo Finance's keyless spark endpoint.
Panel {
  id: root
  moduleName: "tzunami.tickers"
  ipcTarget: "tzunami.tickers"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  readonly property string configPath: Quickshell.env("HOME") + "/.config/omarchy/tickers.json"

  property var config: Model.parseConfig("")
  property var quotes: ({})
  property var lastUpdated: null
  property bool fetchFailed: false

  // Symbols already requested this refresh cycle, so unknown tickers aren't
  // re-requested in a loop while chasing FX pairs.
  property var attempted: ({})
  property var fetchQueue: []
  property int fetchPasses: 0
  property bool refreshQueued: false
  readonly property bool fetching: sparkProc.running || fetchQueue.length > 0

  property int rotateIndex: 0
  readonly property var primaryUnit: config.units.length > 0 ? config.units[0] : null
  readonly property string label: {
    var n = config.tickers.length
    if (n === 0 || !primaryUnit) return ""
    return Model.barText(config.tickers[rotateIndex % n], primaryUnit, quotes, config.barLabel)
  }
  readonly property var labelParts: {
    var n = config.tickers.length
    if (n === 0 || !primaryUnit) return ({ head: "", price: "", tail: "" })
    return Model.barParts(config.tickers[rotateIndex % n], primaryUnit, quotes, config.barLabel)
  }

  // Day's move of the ticker the bar shows, and the color the bar tints it
  // (transparent = leave the bar's own color alone).
  readonly property int labelDirection: {
    var n = config.tickers.length
    if (n === 0 || !primaryUnit) return 0
    return Model.barDirection(config.tickers[rotateIndex % n], primaryUnit, quotes)
  }
  readonly property color labelColor: !config.colorChange || labelDirection === 0
    ? "transparent"
    : (labelDirection > 0 ? upColor : downColor)

  property bool settingsOpen: false
  property bool editing: false
  property var suggestions: []
  property int suggestionIndex: 0
  property string searchTarget: ""      // "ticker" | "unit"
  property string searchPending: ""
  property string searchActive: ""

  property color upColor: "#8fc68f"
  property color downColor: "#e07a7a"

  readonly property real symbolColWidth: Style.space(150)
  readonly property real cellWidth: Style.space(108)
  readonly property real actionsWidth: editing ? Style.space(100) : 0
  readonly property real tableWidth: symbolColWidth + config.units.length * cellWidth + actionsWidth
  readonly property color dim: Qt.darker(root.bar ? root.bar.foreground : Color.foreground, 1.5)
  readonly property color fg: root.bar ? root.bar.foreground : Color.foreground
  readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family

  // ---- Panel lifecycle

  function open() {
    root.controller.show()
    if (!fetching) refresh()
  }

  function openFromHotkey() {
    root.controller.show()
    if (!fetching) refresh()
    Qt.callLater(function() {
      if (root.opened) setCenterHoverRevealSuppressed(true)
    })
  }

  function close() {
    setCenterHoverRevealSuppressed(false)
    stopEditing()
    settingsOpen = false
    root.controller.hide()
  }

  function toggle() {
    if (root.opened) root.close()
    else root.openFromHotkey()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  function setCenterHoverRevealSuppressed(value) {
    if (root.bar && typeof root.bar.setCenterHoverRevealSuppressed === "function")
      root.bar.setCenterHoverRevealSuppressed(value)
    else if (root.bar && "centerHoverRevealSuppressed" in root.bar)
      root.bar.centerHoverRevealSuppressed = value
  }

  function step(delta) {
    var n = config.tickers.length
    if (n === 0) return
    rotateIndex = ((rotateIndex + delta) % n + n) % n
    rotateTimer.restart()
  }

  // ---- Config

  function applyConfig(next) {
    var before = Model.serializeConfig(root.config)
    root.config = next
    if (rotateIndex >= next.tickers.length) rotateIndex = 0
    if (Model.serializeConfig(next) !== before) fetchMissing()
  }

  function saveConfig(next) {
    applyConfig(next)
    configFile.setText(Model.serializeConfig(next))
  }

  FileView {
    id: configFile
    path: root.configPath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.applyConfig(Model.parseConfig(text()))
    // First run: write the defaults so there is a file to hand-edit.
    onLoadFailed: root.saveConfig(Model.parseConfig(""))
  }

  FileView {
    id: themeColors
    path: Color.currentThemePath + "/colors.toml"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      root.upColor = Model.themeColor(text(), "green", "#8fc68f")
      root.downColor = Model.themeColor(text(), "red", "#e07a7a")
    }
  }

  // ---- Fetching

  function refresh() {
    if (fetching) {
      refreshQueued = true
      return
    }
    attempted = ({})
    fetchPasses = 0
    startFetch(Model.requiredSymbols(config, quotes))
  }

  // Price only what is new (just-added ticker/unit) without refetching the rest.
  function fetchMissing() {
    if (fetching) {
      refreshQueued = true
      return
    }
    fetchPasses = 0
    var missing = Model.missingSymbols(config, quotes).filter(function(s) { return !attempted[s] })
    if (missing.length > 0) startFetch(missing)
  }

  function startFetch(symbols) {
    if (symbols.length === 0) return
    var seen = {}
    for (var k in attempted) seen[k] = true
    for (var i = 0; i < symbols.length; i++) seen[symbols[i]] = true
    attempted = seen
    fetchFailed = false
    fetchQueue = Model.chunk(symbols, 20)
    runNextChunk()
  }

  function runNextChunk() {
    if (fetchQueue.length === 0) {
      finishPass()
      return
    }
    var next = fetchQueue[0]
    fetchQueue = fetchQueue.slice(1)
    sparkProc.command = ["curl", "-fsS", "--max-time", "10", "-A", "Mozilla/5.0", Model.sparkUrl(next)]
    sparkProc.running = true
  }

  // A pass can reveal new quote currencies (e.g. SHOP.TO is in CAD), whose
  // FX pairs are then fetched in a follow-up pass.
  function finishPass() {
    var missing = Model.missingSymbols(config, quotes).filter(function(s) { return !attempted[s] })
    if (missing.length > 0 && fetchPasses < 3) {
      fetchPasses++
      startFetch(missing)
      return
    }
    if (!fetchFailed) lastUpdated = new Date()
    if (refreshQueued) {
      refreshQueued = false
      Qt.callLater(root.fetchMissing)
    }
  }

  Process {
    id: sparkProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var parsed = Model.parseSpark(text)
        var any = false
        for (var k in parsed) { any = true; break }
        if (any) root.quotes = Model.mergeQuotes(root.quotes, parsed)
        else root.fetchFailed = true
      }
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) root.fetchFailed = true
      Qt.callLater(root.runNextChunk)
    }
  }

  Timer {
    id: refreshTimer
    interval: root.config.refreshSeconds * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer {
    id: rotateTimer
    interval: root.config.rotateSeconds * 1000
    running: root.config.tickers.length > 1
    repeat: true
    onTriggered: root.rotateIndex = (root.rotateIndex + 1) % Math.max(1, root.config.tickers.length)
  }

  // ---- Editing

  function startEditing() {
    editing = true
    suggestions = []
    Qt.callLater(function() { tickerField.forceActiveFocus() })
  }

  function stopEditing() {
    if (!editing) return
    editing = false
    suggestions = []
    searchDebounce.stop()
    tickerField.text = ""
    unitField.text = ""
    Qt.callLater(function() { if (keyCatcher) keyCatcher.forceActiveFocus() })
  }

  function onFieldEdited(target, text) {
    searchTarget = target
    suggestionIndex = 0
    var query = String(text).trim()
    if (query.length < 1) {
      suggestions = []
      searchDebounce.stop()
      return
    }
    suggestions = localSuggestions(target, query)
    searchPending = query
    searchDebounce.restart()
  }

  // Aliases that resolve without the network (CAD, BTC, gold...) go first.
  function localSuggestions(target, query) {
    var unit = Model.unitFromInput(query)
    if (!unit) return []
    if (target === "unit")
      return [{ symbol: unit.symbol, name: unit.label === "USD" ? "US dollar" : unit.label, description: "Unit", unit: unit }]
    if (unit.symbol === "") return []
    return [{ symbol: unit.symbol, name: unit.label, description: "Alias" }]
  }

  function startSearch() {
    searchActive = searchPending
    searchProc.command = ["curl", "-fsS", "--max-time", "6", "-A", "Mozilla/5.0", Model.searchUrl(searchActive)]
    searchProc.running = true
  }

  Timer {
    id: searchDebounce
    interval: 300
    onTriggered: if (!searchProc.running) root.startSearch()
  }

  Process {
    id: searchProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (!root.editing) return
        var field = root.searchTarget === "unit" ? unitField : tickerField
        if (field.text.trim() === root.searchActive) {
          var local = root.localSuggestions(root.searchTarget, root.searchActive)
          var seen = {}
          for (var i = 0; i < local.length; i++) seen[local[i].symbol] = true
          var remote = Model.parseSearch(text).filter(function(s) { return !seen[s.symbol] })
          root.suggestions = local.concat(remote).slice(0, 6)
        }
        if (root.searchPending !== root.searchActive) Qt.callLater(root.startSearch)
      }
    }
  }

  function commit(target) {
    var field = target === "unit" ? unitField : tickerField
    var text = field.text.trim()
    if (text === "") return
    var pick = (searchTarget === target && suggestions.length > 0)
      ? suggestions[Math.max(0, Math.min(suggestionIndex, suggestions.length - 1))]
      : null
    if (target === "ticker") {
      var alias = Model.unitFromInput(text)
      var symbol = pick ? pick.symbol : (alias && alias.symbol !== "" ? alias.symbol : text.toUpperCase())
      saveConfig(Model.withTicker(config, { symbol: symbol, name: pick ? pick.name : "" }))
    } else {
      var unit = pick ? (pick.unit || Model.unitFromSymbol(pick.symbol)) : (Model.unitFromInput(text) || Model.unitFromSymbol(text))
      saveConfig(Model.withUnit(config, unit))
    }
    field.text = ""
    suggestions = []
  }

  function pickSuggestion(index) {
    suggestionIndex = index
    commit(searchTarget)
    var field = searchTarget === "unit" ? unitField : tickerField
    field.forceActiveFocus()
  }

  function fieldKey(event, target) {
    if (event.key === Qt.Key_Escape) {
      root.stopEditing()
      event.accepted = true
    } else if (event.key === Qt.Key_Down) {
      if (suggestionIndex < suggestions.length - 1) suggestionIndex++
      event.accepted = true
    } else if (event.key === Qt.Key_Up) {
      if (suggestionIndex > 0) suggestionIndex--
      event.accepted = true
    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
      root.commit(target)
      event.accepted = true
    } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
      suggestions = []
      var other = target === "unit" ? tickerField : unitField
      other.forceActiveFocus()
      event.accepted = true
    }
  }

  function changeColor(change) {
    var d = Model.changeDirection(change)
    return d > 0 ? root.upColor : (d < 0 ? root.downColor : root.dim)
  }

  function updatedText() {
    if (fetching) return "Updating…"
    if (fetchFailed && !lastUpdated) return "Offline"
    if (!lastUpdated) return ""
    return (fetchFailed ? "Stale · " : "Updated ") + Qt.formatTime(lastUpdated, "HH:mm")
  }

  IpcHandler {
    target: root.ipcTarget

    function open(): void { root.openFromHotkey() }
    function close(): void { root.close() }
    function show(): void { root.openFromHotkey() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): void { root.refresh() }
    function next(): void { root.step(1) }
    function edit(): void { root.openFromHotkey(); root.startEditing() }
    function settings(): void { root.openFromHotkey(); root.settingsOpen = true }
  }

  // ---- UI

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: true
    focusTarget: keyCatcher
    // contentWidth is the card's outer width, so add its padding on both sides.
    contentWidth: panel.fittedContentWidth(Math.max(Style.space(420), root.tableWidth + Style.space(28) + panel.padding * 2))
    contentHeight: panel.fittedContentHeight(mainColumn.implicitHeight, Style.space(640))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: root.editing
      onReturnRequested: root.startEditing()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r") root.refresh()
        else if (t === "e") root.startEditing()
        else if (t === "s") root.settingsOpen = !root.settingsOpen
      }

      Flickable {
        id: scroller
        anchors.fill: parent
        contentWidth: width
        contentHeight: mainColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        Column {
          id: mainColumn
          width: scroller.width
          spacing: Style.space(10)

          // ---- Header
          Item {
            width: parent.width
            height: Math.max(titleText.implicitHeight, headerActions.implicitHeight)

            Text {
              id: titleText
              anchors.left: parent.left
              anchors.leftMargin: Style.space(12)
              anchors.verticalCenter: parent.verticalCenter
              text: "Markets"
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.heading
              font.bold: true
            }

            Row {
              id: headerActions
              anchors.right: parent.right
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(6)

              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.updatedText()
                color: root.fetchFailed ? root.downColor : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              PanelActionButton {
                anchors.verticalCenter: parent.verticalCenter
                iconText: "󰑐"
                tooltipText: "Refresh (r)"
                foreground: root.fg
                enabled: !root.fetching
                onClicked: root.refresh()
              }

              PanelActionButton {
                anchors.verticalCenter: parent.verticalCenter
                iconText: root.editing ? "󰄬" : "󰏫"
                tooltipText: root.editing ? "Done" : "Edit watchlist (e)"
                foreground: root.fg
                onClicked: root.editing ? root.stopEditing() : root.startEditing()
              }

              PanelActionButton {
                anchors.verticalCenter: parent.verticalCenter
                iconText: "\u{F0493}"
                tooltipText: root.settingsOpen ? "Close settings (s)" : "Settings (s)"
                foreground: root.settingsOpen ? Color.accent : root.fg
                onClicked: root.settingsOpen = !root.settingsOpen
              }
            }
          }

          // ---- Settings
          Column {
            id: settingsSection
            visible: root.settingsOpen
            width: parent.width
            spacing: Style.space(10)

            Rectangle {
              width: parent.width
              height: Style.spacing.hairline
              color: root.fg
              opacity: 0.12
            }

            Item {
              x: Style.space(12)
              width: parent.width - Style.space(24)
              height: Math.max(rotateLabel.implicitHeight, rotateField.implicitHeight)

              Column {
                id: rotateLabel
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(1)

                Text {
                  textFormat: Text.PlainText
                  text: "Display time"
                  color: root.fg
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                }
                Text {
                  textFormat: Text.PlainText
                  text: "Seconds each price stays in the bar"
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              NumberField {
                id: rotateField
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                from: 1
                to: 3600
                value: root.config.rotateSeconds
                foreground: root.fg
                fontFamily: root.fontFamily
                onModified: function(value) { root.saveConfig(Model.withRotateSeconds(root.config, value)) }
              }
            }

            Item {
              x: Style.space(12)
              width: parent.width - Style.space(24)
              height: Math.max(labelModeLabel.implicitHeight, labelModeGroup.implicitHeight)

              Column {
                id: labelModeLabel
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(1)

                Text {
                  textFormat: Text.PlainText
                  text: "Show in bar"
                  color: root.fg
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                }
                Text {
                  textFormat: Text.PlainText
                  text: "Ticker symbol or company name"
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              ButtonGroup {
                id: labelModeGroup
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                options: [
                  { value: "ticker", label: "Ticker" },
                  { value: "name", label: "Name" }
                ]
                value: root.config.barLabel
                foreground: root.fg
                fontFamily: root.fontFamily
                focusable: false
                onChanged: function(value) { root.saveConfig(Model.withBarLabel(root.config, value)) }
              }
            }

            Item {
              x: Style.space(12)
              width: parent.width - Style.space(24)
              height: Math.max(colorLabel.implicitHeight, colorSwitch.implicitHeight)

              Column {
                id: colorLabel
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(1)

                Text {
                  textFormat: Text.PlainText
                  text: "Color by change"
                  color: root.fg
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                }
                Text {
                  textFormat: Text.PlainText
                  text: "Price in green when up, red when down"
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              ToggleSwitch {
                id: colorSwitch
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                checked: root.config.colorChange
                foreground: root.fg
                onToggled: root.saveConfig(Model.withColorChange(root.config, !root.config.colorChange))
              }
            }

            Item { width: 1; height: Style.space(2) }
          }

          // ---- Column headers: click a unit to make it the bar's unit.
          Row {
            x: Style.space(12)
            visible: root.config.units.length > 0

            Item { width: root.symbolColWidth; height: 1 }

            Repeater {
              model: root.config.units

              Item {
                id: unitHeader
                required property var modelData
                required property int index
                width: root.cellWidth
                height: unitLabel.implicitHeight + Style.space(6)

                Row {
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(4)

                  PanelActionButton {
                    visible: root.editing
                    anchors.verticalCenter: parent.verticalCenter
                    size: Style.space(16)
                    fontSize: Style.font.caption
                    iconText: "✕"
                    tooltipText: "Remove " + unitHeader.modelData.label
                    foreground: root.fg
                    hoverColor: root.bar ? root.bar.urgent : Color.urgent
                    onClicked: root.saveConfig(Model.withoutUnit(root.config, Model.unitKey(unitHeader.modelData)))
                  }

                  Text {
                    id: unitLabel
                    anchors.verticalCenter: parent.verticalCenter
                    text: (unitHeader.index === 0 ? "● " : "") + unitHeader.modelData.label.toUpperCase()
                    color: unitHeader.index === 0 ? root.fg : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.letterSpacing: 1
                    font.bold: unitHeader.index === 0

                    MouseArea {
                      anchors.fill: parent
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.saveConfig(Model.withPrimaryUnit(root.config, Model.unitKey(unitHeader.modelData)))
                    }
                  }
                }
              }
            }
          }

          Rectangle {
            width: parent.width
            height: Style.spacing.hairline
            color: root.fg
            opacity: 0.12
          }

          // ---- Rows
          Repeater {
            model: root.config.tickers

            Rectangle {
              id: row
              required property var modelData
              required property int index
              readonly property var quote: root.quotes[modelData.symbol] || null
              readonly property bool unknown: !quote && !!root.attempted[modelData.symbol] && !root.fetching

              width: mainColumn.width
              height: rowContent.implicitHeight + Style.space(8)
              radius: Style.cornerRadius
              color: index === root.rotateIndex % Math.max(1, root.config.tickers.length)
                ? Style.normalFillFor(root.fg, Color.accent) : "transparent"

              Row {
                id: rowContent
                x: Style.space(12)
                anchors.verticalCenter: parent.verticalCenter

                Column {
                  width: root.symbolColWidth
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(1)

                  Text {
                    width: parent.width - Style.space(8)
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: Model.tickerLabel(row.modelData)
                    color: root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                  }
                  Text {
                    width: parent.width - Style.space(8)
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    text: row.unknown ? "Unknown symbol" : (row.quote && row.quote.name ? row.quote.name : row.modelData.name)
                    color: row.unknown ? root.downColor : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }

                Repeater {
                  model: root.config.units

                  Column {
                    id: cell
                    required property var modelData
                    readonly property var conv: Model.convert(row.modelData.symbol, modelData, root.quotes)
                    width: root.cellWidth
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(1)

                    Text {
                      width: parent.width
                      horizontalAlignment: Text.AlignRight
                      textFormat: Text.PlainText
                      text: cell.conv ? Model.formatValue(cell.conv.value) : "—"
                      color: root.fg
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                    }
                    Text {
                      width: parent.width
                      horizontalAlignment: Text.AlignRight
                      textFormat: Text.PlainText
                      text: cell.conv ? Model.formatChange(cell.conv.change) : " "
                      color: root.changeColor(cell.conv ? cell.conv.change : null)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }
                }

                Row {
                  visible: root.editing
                  width: root.actionsWidth
                  leftPadding: Style.space(10)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(2)

                  PanelActionButton {
                    iconText: "󰁝"
                    tooltipText: "Move up"
                    foreground: root.fg
                    enabled: row.index > 0
                    onClicked: root.saveConfig(Model.moveTicker(root.config, row.modelData.symbol, -1))
                  }
                  PanelActionButton {
                    iconText: "󰁅"
                    tooltipText: "Move down"
                    foreground: root.fg
                    enabled: row.index < root.config.tickers.length - 1
                    onClicked: root.saveConfig(Model.moveTicker(root.config, row.modelData.symbol, 1))
                  }
                  PanelActionButton {
                    iconText: "✕"
                    tooltipText: "Remove " + Model.tickerLabel(row.modelData)
                    foreground: root.fg
                    hoverColor: root.bar ? root.bar.urgent : Color.urgent
                    onClicked: root.saveConfig(Model.withoutTicker(root.config, row.modelData.symbol))
                  }
                }
              }

              MouseArea {
                anchors.fill: parent
                z: -1
                acceptedButtons: Qt.LeftButton
                onClicked: { root.rotateIndex = row.index; rotateTimer.restart() }
              }
            }
          }

          Text {
            visible: root.config.tickers.length === 0 || root.config.units.length === 0
            x: Style.space(12)
            text: root.config.tickers.length === 0 ? "No tickers yet — press e to add some." : "No units yet — press e to add CAD, BTC, gold…"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            font.italic: true
          }

          // ---- Editor
          Column {
            visible: root.editing
            width: parent.width
            spacing: Style.space(8)

            Rectangle {
              width: parent.width
              height: Style.spacing.hairline
              color: root.fg
              opacity: 0.12
            }

            Row {
              x: Style.space(12)
              spacing: Style.space(10)

              TextField {
                id: tickerField
                width: Style.space(200)
                placeholderText: "Add ticker: AAPL, BTC, SHOP.TO…"
                foreground: root.fg
                font.family: root.fontFamily
                onTextEdited: root.onFieldEdited("ticker", text)
                onActiveFocusChanged: if (activeFocus && text.trim() !== "") root.onFieldEdited("ticker", text)
                Keys.onPressed: function(event) { root.fieldKey(event, "ticker") }
              }

              TextField {
                id: unitField
                width: Style.space(200)
                placeholderText: "Add unit: CAD, BTC, gold…"
                foreground: root.fg
                font.family: root.fontFamily
                onTextEdited: root.onFieldEdited("unit", text)
                onActiveFocusChanged: if (activeFocus && text.trim() !== "") root.onFieldEdited("unit", text)
                Keys.onPressed: function(event) { root.fieldKey(event, "unit") }
              }
            }

            Column {
              visible: root.suggestions.length > 0
              width: parent.width
              spacing: 0

              Repeater {
                model: root.suggestions

                Rectangle {
                  required property var modelData
                  required property int index
                  width: parent.width
                  height: suggestionRow.implicitHeight + Style.space(10)
                  radius: Style.cornerRadius
                  color: index === root.suggestionIndex ? Style.hoverFillFor(root.fg, Color.accent) : "transparent"

                  Row {
                    id: suggestionRow
                    x: Style.space(12)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(8)

                    Text {
                      textFormat: Text.PlainText
                      text: modelData.symbol || "USD"
                      color: index === root.suggestionIndex ? Style.hoverStateColor(root.fg, Color.accent) : root.fg
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      font.bold: true
                    }
                    Text {
                      textFormat: Text.PlainText
                      text: modelData.name
                      color: root.fg
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                    }
                    Text {
                      textFormat: Text.PlainText
                      text: modelData.description
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      anchors.verticalCenter: parent.verticalCenter
                    }
                  }

                  MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onPositionChanged: root.suggestionIndex = index
                    onClicked: root.pickSuggestion(index)
                  }
                }
              }
            }
          }

          Text {
            x: Style.space(12)
            width: parent.width - Style.space(24)
            wrapMode: Text.WordWrap
            text: root.editing
              ? "Enter adds the highlighted match · Tab switches fields · Esc finishes"
              : "e edit · r refresh · s settings · click a unit to show it in the bar · scroll the bar pill to switch tickers"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }
  }
}
