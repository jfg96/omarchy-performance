import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

Panel {
  id: root
  moduleName: "oma.performance"
  // The `oma.performance` IPC target belongs to the service, which exists
  // once. A widget registering it would register it once per monitor.
  manageIpc: false

  // The host may replace moduleName with an instance id. Keep the manifest id
  // stable for registry lookups.
  readonly property string manifestPluginId: "oma.performance"

  // The bar builds one of these per monitor, so this file owns no collector,
  // no sample and no IPC target. All of that lives in the `service` entry
  // point, which the shell loads exactly once; everything below is a view onto
  // it plus this popup's own cursor and sort order. See Service.qml.
  readonly property var engine: bar && bar.shell && typeof bar.shell.serviceFor === "function"
    ? bar.shell.serviceFor(manifestPluginId)
    : null

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  property string sortMode: String(setting("processSort", "cpu")) === "memory" ? "memory" : "cpu"
  property bool cursorActive: false
  property string focusSection: "sort"
  property int selectedIndex: 0
  property int performancePhraseIndex: 0
  property bool viewRegistered: false

  readonly property var performancePhrases: [
    "Crunching numbers",
    "Watching cycles",
    "Counting bytes",
    "Cooling cores",
    "Sorting processes",
    "Balancing workloads",
    "Reading thermals",
    "Keeping score"
  ]

  // Engine state, read under the names the popup already used. A view with no
  // engine reports it as unavailable rather than as an idle machine.
  readonly property var snapshot: engine ? engine.snapshot : ({
    cpu: 0, temperature: -1, memoryUsedBytes: 0, memoryTotalBytes: 0,
    memoryPercent: 0, uptime: 0, disk: null, gpus: [], gpuScanned: false, processes: []
  })
  readonly property string systemError: engine ? engine.systemError : "Performance service is not loaded"
  readonly property string gpuError: engine ? engine.gpuError : ""
  readonly property bool btopAvailable: engine ? engine.btopAvailable : false
  readonly property string sampleState: engine ? engine.sampleState : "error"
  readonly property string gpuSampleState: engine ? engine.gpuSampleState : "error"
  readonly property var displayGpus: engine ? engine.displayGpus : []
  readonly property bool gpuCurrent: engine ? engine.gpuCurrent : false
  readonly property var health: engine ? engine.health : Model.status(0, 0, -1, [], null)
  readonly property bool hasSample: engine ? engine.hasSample : false
  readonly property string sampleNotice: (hasSample ? "Last sample " + Math.max(0, Math.floor((engine.nowMs - engine.lastSystemSampleAt) / 1000)) + "s ago" : "")
    + (systemError !== "" ? (hasSample ? " · " : "") + systemError : "")
  // A retained system snapshot is useful for gauges, but an exited process
  // must never look like a live row after collection stalls or fails.
  readonly property var topProcesses: sampleState === "current"
    ? Model.topProcesses(groupProcesses ? Model.groupProcesses(snapshot.processes) : snapshot.processes,
      sortMode, processCount) : []
  // From the bar entry's settings, which Omarchy's bar editor can change.
  readonly property int processCount: Model.processCountSetting(setting("processCount", 5))
  readonly property bool groupProcesses: setting("groupProcesses", true) !== false
  readonly property bool alarming: health.level > 0
  readonly property string heroMetaText: sampleState === "error" ? "Data unavailable"
    : sampleState === "stale" ? "Reading out of date"
    : sampleState === "loading" ? "Collecting data"
    : health.level > 0 ? health.title
    : performancePhrases[performancePhraseIndex % performancePhrases.length]

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onTopProcessesChanged: if (focusSection === "process" && selectedIndex >= topProcesses.length) {
    if (topProcesses.length > 0) selectedIndex = topProcesses.length - 1
    else { focusSection = "sort"; selectedIndex = 0 }
  }

  // Refresh and the full activity monitor sit in the hero, as Omarchy's
  // network panel puts its own quick actions there. Left and right walk them.
  readonly property int heroActionCount: btopAvailable ? 2 : 1

  // Fast sampling follows the popup and there is one popup per monitor, so
  // the engine counts open views instead of tracking a single flag.
  function syncOpenState() {
    if (!engine || opened === viewRegistered) return
    viewRegistered = opened
    if (opened) engine.viewOpened()
    else engine.viewClosed()
  }
  onEngineChanged: { viewRegistered = false; syncOpenState() }
  Component.onCompleted: syncOpenState()
  Component.onDestruction: if (engine && viewRegistered) engine.viewClosed()

  function refresh() { if (engine) engine.refresh() }

  function selectSort(mode) {
    if (mode !== "cpu" && mode !== "memory") return
    sortMode = mode
    root.settings = Object.assign({}, root.settings, { processSort: mode })
    if (root.bar && root.bar.shell) root.bar.shell.updateEntryInline(root.moduleName, root.settings)
  }

  function openBtop() {
    if (!btopAvailable) return
    close()
    if (bar) bar.run("omarchy-launch-or-focus-tui btop")
    else Quickshell.execDetached(["omarchy-launch-or-focus-tui", "btop"])
  }

  function moveCursor(dx, dy) {
    cursorActive = true
    if (dx !== 0) {
      if (focusSection === "sort") selectSort(dx < 0 ? "cpu" : "memory")
      else if (focusSection === "hero") selectedIndex = Math.max(0, Math.min(heroActionCount - 1, selectedIndex + dx))
      return
    }
    if (dy > 0) {
      if (focusSection === "hero") { focusSection = "sort"; selectedIndex = 0 }
      else if (focusSection === "sort") { if (topProcesses.length > 0) { focusSection = "process"; selectedIndex = 0 } }
      else if (focusSection === "process" && selectedIndex < topProcesses.length - 1) selectedIndex++
    } else if (dy < 0) {
      if (focusSection === "process" && selectedIndex > 0) selectedIndex--
      else if (focusSection === "process") { focusSection = "sort"; selectedIndex = 0 }
      else if (focusSection === "sort") { focusSection = "hero"; selectedIndex = 0 }
    }
  }

  function activateCursor() {
    if (focusSection === "hero") { if (selectedIndex === 1 && btopAvailable) openBtop(); else refresh() }
    else if (focusSection === "sort") selectSort(sortMode === "cpu" ? "memory" : "cpu")
    else if (btopAvailable && focusSection === "process") openBtop()
  }

  function hoverHero(index) {
    cursorActive = true
    focusSection = "hero"
    selectedIndex = index
  }

  Timer {
    id: performancePhraseTimer
    interval: 2800
    running: root.opened && root.health.level === 0
    repeat: true
    onTriggered: performancePhraseSwap.restart()
  }

  SequentialAnimation {
    id: performancePhraseSwap
    PropertyAnimation {
      target: hero
      property: "metaOpacity"
      to: 0.0
      duration: Style.duration(120)
      easing.type: Easing.OutCubic
    }
    ScriptAction {
      script: root.performancePhraseIndex = (root.performancePhraseIndex + 1) % root.performancePhrases.length
    }
    PropertyAnimation {
      target: hero
      property: "metaOpacity"
      to: 1.0
      duration: Style.duration(180)
      easing.type: Easing.OutCubic
    }
  }

  onHealthChanged: {
    if (health.level > 0) {
      performancePhraseSwap.stop()
      hero.metaOpacity = 1.0
    }
  }

  onOpenedChanged: {
    if (opened) {
      cursorActive = false
      focusSection = "hero"
      selectedIndex = 0
      Qt.callLater(function() { keyCatcher.forceActiveFocus() })
    }
    syncOpenState()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰍛"
    active: root.alarming || root.sampleState === "stale" || root.sampleState === "error"
    tooltipText: root.sampleState === "current"
      ? "CPU " + Math.round(root.snapshot.cpu) + "% · RAM " + Math.round(root.snapshot.memoryPercent) + "%"
      : root.heroMetaText + (root.sampleNotice !== "" ? " · " + root.sampleNotice : "")
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton && root.btopAvailable) root.openBtop()
      else if (buttonCode === Qt.MiddleButton) root.refresh()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(contentColumn.implicitHeight, Style.space(650))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      // Keys act only on a visible cursor: Enter or Space meant for another
      // window must not change the sort or open btop as the panel opens.
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Flickable {
        anchors.fill: parent
        contentWidth: width
        contentHeight: contentColumn.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        clip: true

        Column {
          id: contentColumn
          width: parent.width
          spacing: Style.space(12)

          PanelHero {
            id: hero
            title: "System performance"
            meta: root.heroMetaText
            detail: root.hasSample ? "UP " + Model.formatUptime(root.snapshot.uptime) : "Waiting for first sample"
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconComponent: Component {
              Text {
                text: root.sampleState === "stale" || root.sampleState === "error" || root.health.level === 2
                  ? "󰈸" : (root.health.level === 1 ? "󰓅" : "󰍛")
                color: root.sampleState === "stale" || root.sampleState === "error" ? root.urgent
                  : root.levelColor(root.health.level)
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
              }
            }
            trailingControl: Component {
              Row {
                spacing: Style.space(8)

                PanelActionButton {
                  anchors.verticalCenter: parent.verticalCenter
                  iconText: "󰑐"
                  tooltipText: "Refresh now"
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  fontSize: Style.font.subtitle * 1.5
                  hasCursor: root.cursorActive && root.focusSection === "hero" && root.selectedIndex === 0
                  onHovered: function(on) { if (on) root.hoverHero(0) }
                  onClicked: root.refresh()
                }

                PanelActionButton {
                  visible: root.btopAvailable
                  anchors.verticalCenter: parent.verticalCenter
                  iconText: "󰨇"
                  tooltipText: "Open full activity monitor"
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  fontSize: Style.font.subtitle * 1.5
                  hasCursor: root.cursorActive && root.focusSection === "hero" && root.selectedIndex === 1
                  onHovered: function(on) { if (on) root.hoverHero(1) }
                  onClicked: root.openBtop()
                }
              }
            }
          }

          Text {
            visible: root.sampleState === "stale" || root.sampleState === "error"
            width: parent.width
            text: root.sampleNotice
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          PanelSeparator { width: parent.width }

          // As in Omarchy's power panel: flat sections, a bar under each
          // reading and its details as dimmed labels with values at the far end.
          Row {
            width: parent.width
            spacing: Style.space(16)

            MetricBlock {
              width: (parent.width - parent.spacing) / 2
              title: "CPU"
              value: root.hasSample ? Math.round(root.snapshot.cpu) + "%" : "—"
              ratio: root.snapshot.cpu / 100
              level: root.health.cpuCritical ? 2 : (root.health.cpuWarning ? 1 : 0)
              note: root.hasSample ? "" : "Waiting for sample"
              pairs: root.hasSample ? [
                { label: "Temperature", value: root.snapshot.temperature >= 0 ? Math.round(root.snapshot.temperature) + "°C" : "—",
                  level: root.health.cpuTemperatureCritical ? 2 : (root.health.cpuTemperatureWarning ? 1 : 0) },
                { label: "Logical CPUs", value: String(root.snapshot.cpuCount || "—") },
                { label: "Load", value: Model.formatLoad(root.snapshot.load) }
              ] : []
            }

            MetricBlock {
              width: (parent.width - parent.spacing) / 2
              title: "MEMORY"
              value: root.hasSample ? Math.round(root.snapshot.memoryPercent) + "%" : "—"
              ratio: root.snapshot.memoryPercent / 100
              level: root.health.memoryCritical ? 2 : (root.health.memoryWarning ? 1 : 0)
              note: root.hasSample ? "" : "Waiting for sample"
              pairs: root.hasSample ? [
                { label: "Used", value: Model.formatBytes(root.snapshot.memoryUsedBytes) },
                { label: "Total", value: Model.formatBytes(root.snapshot.memoryTotalBytes) },
                { label: "Cached", value: root.snapshot.cachedBytes !== null && root.snapshot.cachedBytes !== undefined
                  ? Model.formatBytes(root.snapshot.cachedBytes) : "—" },
                { label: "Swap", value: Model.formatSwap(root.snapshot.swapUsedBytes, root.snapshot.swapTotalBytes) }
              ] : []
            }
          }

          PanelSeparator { width: parent.width }

          PanelSectionHeader {
            text: "CPU · LAST MINUTE"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          // The last minute of CPU usage, one column per two seconds, drawn
          // like the power panel's battery history.
          Item {
            id: cpuHistoryChart
            width: parent.width
            implicitHeight: Style.space(28)
            readonly property var slots: root.engine
              ? Model.historySlots(root.engine.cpuHistory, root.engine.nowMs, root.engine.historyWindowMs, 30) : []
            readonly property real slot: width / 30

            Repeater {
              model: cpuHistoryChart.slots

              Item {
                required property var modelData
                required property int index
                x: Math.round(index * cpuHistoryChart.slot)
                width: Math.round((index + 1) * cpuHistoryChart.slot) - x - 1
                height: cpuHistoryChart.height

                Rectangle {
                  anchors.fill: parent
                  color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.08)
                }

                Rectangle {
                  visible: modelData !== null
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.bottom: parent.bottom
                  height: modelData === null ? 0 : Math.max(1, parent.height * Math.min(100, modelData) / 100)
                  color: root.levelColor(modelData >= Model.THRESHOLDS.cpu.critical ? 2
                    : modelData >= Model.THRESHOLDS.cpu.warning ? 1 : 0)
                  opacity: 0.85
                }
              }
            }

            MouseArea {
              id: cpuHistoryHover
              anchors.fill: parent
              hoverEnabled: true
              acceptedButtons: Qt.NoButton
            }

            PanelToolTip {
              visible: cpuHistoryHover.containsMouse
              text: "CPU usage over the last minute"
              panelForeground: root.foreground
              fontFamily: root.fontFamily
            }
          }

          PanelSeparator { width: parent.width }

          GridLayout {
            id: gpuGrid
            visible: root.snapshot.gpus.length > 0
            width: parent.width
            columns: root.snapshot.gpus.length === 1 ? 1 : 2
            columnSpacing: Style.space(16)
            rowSpacing: Style.space(12)

            Repeater {
              model: root.displayGpus

              MetricBlock {
                required property var modelData
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                Layout.preferredWidth: (gpuGrid.width - gpuGrid.columnSpacing * (gpuGrid.columns - 1)) / gpuGrid.columns
                title: Model.gpuName(modelData)
                tooltip: root.gpuCurrent ? Model.gpuTooltip(modelData)
                  : (root.gpuError !== "" ? root.gpuError : "GPU reading out of date")
                value: root.gpuCurrent && modelData.usage !== null ? Math.round(modelData.usage) + "%" : "—"
                ratio: root.gpuCurrent && modelData.usage !== null ? modelData.usage / 100 : 0
                note: root.gpuCurrent ? Model.gpuNote(modelData)
                  : root.gpuSampleState === "loading" ? "Waiting for GPU sample"
                  : root.gpuSampleState === "error" ? "GPU data unavailable" : "GPU reading out of date"
                pairs: root.gpuCurrent ? Model.gpuPairs(modelData) : []
              }
            }
          }

          MetricBlock {
            visible: root.snapshot.gpus.length === 0
            width: parent.width
            title: "GPU"
            value: "—"
            note: root.gpuCurrent && root.snapshot.gpuScanned ? "No graphics device detected"
              : root.gpuSampleState === "loading" ? "Waiting for GPU sample"
              : root.gpuSampleState === "error" ? "GPU data unavailable" : "GPU reading out of date"
          }

          PanelSeparator { width: parent.width }

          MetricBlock {
            width: parent.width
            title: "STORAGE"
            value: root.snapshot.disk && root.snapshot.disk.total > 0
              ? Math.round(root.snapshot.disk.used * 100 / root.snapshot.disk.total) + "%" : "—"
            ratio: root.snapshot.disk && root.snapshot.disk.total > 0 ? root.snapshot.disk.used / root.snapshot.disk.total : 0
            level: root.health.storageCritical ? 2 : (root.health.storageWarning ? 1 : 0)
            note: !root.snapshot.disk ? "Unavailable"
              : root.snapshot.disk.total > 0 ? "" : "Capacity unavailable"
            pairColumns: 2
            pairs: root.snapshot.disk ? (root.snapshot.disk.total > 0 ? [
              { label: "Used", value: Model.formatBytes(root.snapshot.disk.used) },
              { label: "Total", value: Model.formatBytes(root.snapshot.disk.total) }
            ] : []).concat([
              { label: "Read", value: Model.formatBytes(root.snapshot.disk.readRate) + "/s" },
              { label: "Write", value: Model.formatBytes(root.snapshot.disk.writeRate) + "/s" }
            ]) : []
          }

          PanelSeparator { width: parent.width }

          Row {
            width: parent.width
            spacing: Style.space(8)

            PanelSectionHeader {
              id: processesHeader
              text: "PROCESSES"
              foreground: root.foreground
              fontFamily: root.fontFamily
              anchors.verticalCenter: parent.verticalCenter
            }

            Item { width: Math.max(0, parent.width - processesHeader.width - cpuButton.width - memoryButton.width - parent.spacing * 3); height: 1 }

            Button {
              id: cpuButton
              text: "CPU"
              selected: root.sortMode === "cpu"
              hasCursor: root.cursorActive && root.focusSection === "sort" && root.sortMode === "cpu"
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(8)
              verticalPadding: Style.space(3)
              onHovered: function(hovered) { if (hovered) { root.cursorActive = true; root.focusSection = "sort" } }
              onClicked: root.selectSort("cpu")
            }

            Button {
              id: memoryButton
              text: "MEM"
              selected: root.sortMode === "memory"
              hasCursor: root.cursorActive && root.focusSection === "sort" && root.sortMode === "memory"
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(8)
              verticalPadding: Style.space(3)
              onHovered: function(hovered) { if (hovered) { root.cursorActive = true; root.focusSection = "sort" } }
              onClicked: root.selectSort("memory")
            }
          }

          Column {
            width: parent.width
            spacing: Style.space(5)

            Item {
              width: parent.width
              height: Style.space(18)

              Text {
                anchors.left: parent.left
                anchors.leftMargin: Style.space(38)
                anchors.verticalCenter: parent.verticalCenter
                text: "PROCESS"
                color: Qt.darker(root.foreground, 1.45)
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              Text {
                anchors.right: cpuEquivalentHeader.left
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                width: root.sortMode === "memory" ? Style.space(72) : Style.space(52)
                text: root.sortMode === "memory" ? "MEMORY" : "TOTAL"
                color: Qt.darker(root.foreground, 1.45)
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
                horizontalAlignment: Text.AlignRight
              }

              Text {
                id: cpuEquivalentHeader
                anchors.right: parent.right
                anchors.rightMargin: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(54)
                text: root.sortMode === "memory" ? "% RAM" : "CPU×"
                color: Qt.darker(root.foreground, 1.45)
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
                horizontalAlignment: Text.AlignRight

                MouseArea {
                  id: cpuEquivalentHeaderHover
                  anchors.fill: parent
                  hoverEnabled: true
                  acceptedButtons: Qt.NoButton
                }

                PanelToolTip {
                  visible: root.sortMode === "cpu" && cpuEquivalentHeaderHover.containsMouse
                  text: "1.00× = one logical CPU"
                  panelForeground: root.foreground
                  fontFamily: root.fontFamily
                }
              }
            }

            Repeater {
              model: root.topProcesses

              ProcessRow {
                required property var modelData
                required property int index
                width: parent.width
                process: modelData
                rank: index + 1
                selected: root.cursorActive && root.focusSection === "process" && root.selectedIndex === index
                sortMode: root.sortMode
                actionAvailable: root.btopAvailable
                onHovered: function() {
                  root.cursorActive = true
                  root.focusSection = "process"
                  root.selectedIndex = index
                }
                onActivated: root.openBtop()
              }
            }

            Text {
              visible: root.topProcesses.length === 0
              width: parent.width
              // A current sample without processes is a light one, taken
              // while every popup was closed; the full one follows at once.
              text: root.sampleState === "current" || root.sampleState === "loading"
                ? "Collecting process activity…" : "Process list out of date"
              color: Qt.darker(root.foreground, 1.4)
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              horizontalAlignment: Text.AlignHCenter
              topPadding: Style.space(10)
              bottomPadding: Style.space(10)
            }
          }
        }
      }
    }
  }

  function levelColor(level) {
    return level >= 2 ? root.urgent : (level === 1 ? Commons.Color.warning : root.foreground)
  }

  // One reading: its name and value on a line, a bar, then an optional note
  // and its details as label/value pairs.
  component MetricBlock: Column {
    id: metricBlock
    property string title: ""
    property string tooltip: ""
    property string value: ""
    property real ratio: 0
    // 0 normal, 1 warning, 2 critical.
    property int level: 0
    property string note: ""
    property var pairs: []
    property int pairColumns: 1
    readonly property color stateColor: root.levelColor(level)

    spacing: Style.space(6)

    Item {
      width: parent.width
      implicitHeight: Math.max(metricTitle.implicitHeight, metricValue.implicitHeight)

      PanelSectionHeader {
        id: metricTitle
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(implicitWidth, Math.max(0, parent.width - metricValue.implicitWidth - Style.space(8)))
        elide: Text.ElideRight
        text: metricBlock.title
        foreground: root.foreground
        fontFamily: root.fontFamily

        MouseArea {
          id: metricTitleHover
          anchors.fill: parent
          hoverEnabled: true
          acceptedButtons: Qt.NoButton
        }

        PanelToolTip {
          visible: metricBlock.tooltip !== "" && metricTitleHover.containsMouse
          text: metricBlock.tooltip
          panelForeground: root.foreground
          fontFamily: root.fontFamily
        }
      }

      Text {
        id: metricValue
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        text: metricBlock.value
        textFormat: Text.PlainText
        color: metricBlock.stateColor
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
        font.bold: true
      }
    }

    Rectangle {
      width: parent.width
      height: Style.space(6)
      radius: height / 2
      color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)

      Rectangle {
        width: parent.width * Math.max(0, Math.min(1, metricBlock.ratio))
        height: parent.height
        radius: parent.radius
        color: metricBlock.stateColor
        Behavior on width { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
      }
    }

    Text {
      visible: metricBlock.note !== ""
      width: parent.width
      text: metricBlock.note
      textFormat: Text.PlainText
      color: root.foreground
      opacity: 0.6
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
    }

    Grid {
      id: pairGrid
      visible: metricBlock.pairs.length > 0
      width: parent.width
      columns: metricBlock.pairColumns
      columnSpacing: Style.space(16)
      rowSpacing: Style.space(2)

      Repeater {
        model: metricBlock.pairs

        InfoPair {
          required property var modelData
          width: (pairGrid.width - pairGrid.columnSpacing * (pairGrid.columns - 1)) / pairGrid.columns
          label: modelData.label
          value: modelData.value
          valueColor: root.levelColor(modelData.level || 0)
        }
      }
    }
  }

  // A detail as Omarchy's panels show one: the label dimmed, the value at the
  // far end in the full foreground.
  component InfoPair: Item {
    property string label: ""
    property string value: ""
    property color valueColor: root.foreground

    implicitHeight: Math.max(pairLabel.implicitHeight, pairValue.implicitHeight)

    Text {
      id: pairLabel
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      width: Math.max(0, parent.width - pairValue.implicitWidth - Style.space(8))
      text: parent.label
      textFormat: Text.PlainText
      color: root.foreground
      opacity: 0.6
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
    }

    Text {
      id: pairValue
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      text: parent.value
      textFormat: Text.PlainText
      color: parent.valueColor
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  component ProcessRow: CursorSurface {
    required property var process
    property int rank: 0
    property bool selected: false
    property string sortMode: "cpu"
    property bool actionAvailable: false
    signal hovered()
    signal activated()

    hasCursor: selected
    foreground: root.foreground
    accent: Commons.Color.accent
    implicitHeight: Style.space(42)

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: actionAvailable ? Qt.PointingHandCursor : Qt.ArrowCursor
      onContainsMouseChanged: if (containsMouse) parent.hovered()
      onClicked: if (parent.actionAvailable) parent.activated()
    }

    // The application a process belongs to, as the dock finds one for a
    // window: its name and icon replace the bare process name when known.
    readonly property var appEntry: typeof DesktopEntries !== "undefined" && DesktopEntries.heuristicLookup
      ? DesktopEntries.heuristicLookup(process.name) : null
    readonly property string appIcon: appEntry && appEntry.icon ? Quickshell.iconPath(String(appEntry.icon), true) : ""

    Image {
      visible: parent.appIcon !== "" && status === Image.Ready
      anchors.left: parent.left
      anchors.leftMargin: Style.space(9)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(20)
      height: width
      sourceSize.width: width * 2
      sourceSize.height: height * 2
      fillMode: Image.PreserveAspectFit
      asynchronous: true
      source: parent.appIcon
    }

    Text {
      visible: parent.appIcon === ""
      anchors.left: parent.left
      anchors.leftMargin: Style.space(9)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(22)
      text: rank
      color: Qt.darker(root.foreground, 1.45)
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
    }

    Column {
      anchors.left: parent.left
      anchors.leftMargin: Style.space(38)
      anchors.right: totalValue.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: 0

      Text {
        width: parent.width
        text: appEntry && appEntry.name ? String(appEntry.name) : process.name
        textFormat: Text.PlainText
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
        elide: Text.ElideRight
      }
      Text {
        text: process.count > 1 ? process.count + " processes" : "PID " + process.pid
        textFormat: Text.PlainText
        color: Qt.darker(root.foreground, 1.45)
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    Text {
      id: totalValue
      anchors.right: cpuEquivalentValue.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      width: sortMode === "memory" ? Style.space(72) : Style.space(52)
      text: sortMode === "memory" ? Model.formatBytes(process.memoryBytes) : process.cpuTotalPercent.toFixed(1) + "%"
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      font.bold: true
      horizontalAlignment: Text.AlignRight
    }

    Text {
      id: cpuEquivalentValue
      anchors.right: parent.right
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(54)
      text: sortMode === "memory" ? process.memoryPercent.toFixed(1) + "%" : process.cpuEquivalent.toFixed(2) + "×"
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      font.bold: true
      horizontalAlignment: Text.AlignRight
    }
  }
}
