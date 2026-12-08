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
    ? Model.topProcesses(snapshot.processes, sortMode, 5) : []
  readonly property bool alarming: health.level > 0
  readonly property string heroMetaText: sampleState === "error" ? "Data unavailable"
    : sampleState === "stale" ? "Reading out of date"
    : sampleState === "loading" ? "Collecting data"
    : health.level > 0 ? health.title
    : performancePhrases[performancePhraseIndex % performancePhrases.length]

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onTopProcessesChanged: if (selectedIndex >= topProcesses.length) selectedIndex = Math.max(0, topProcesses.length - 1)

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
    if (dx !== 0 && focusSection === "sort") {
      selectSort(dx < 0 ? "cpu" : "memory")
      return
    }
    if (dy > 0) {
      if (focusSection === "sort") { focusSection = topProcesses.length > 0 ? "process" : (btopAvailable ? "action" : "sort"); selectedIndex = 0 }
      else if (focusSection === "process" && selectedIndex < topProcesses.length - 1) selectedIndex++
      else focusSection = btopAvailable ? "action" : "sort"
    } else if (dy < 0) {
      if (focusSection === "action") {
        focusSection = topProcesses.length > 0 ? "process" : "sort"
        selectedIndex = Math.max(0, topProcesses.length - 1)
      } else if (focusSection === "process" && selectedIndex > 0) selectedIndex--
      else focusSection = "sort"
    }
  }

  function activateCursor() {
    if (focusSection === "sort") selectSort(sortMode === "cpu" ? "memory" : "cpu")
    else if (btopAvailable && (focusSection === "action" || focusSection === "process")) openBtop()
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
      focusSection = "sort"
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
                color: root.sampleState === "stale" || root.sampleState === "error" || root.health.level > 0
                  ? root.urgent : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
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

          Row {
            width: parent.width
            spacing: Style.space(10)

            MetricCard {
              width: (parent.width - parent.spacing) / 2
              title: "CPU"
              value: root.hasSample ? Math.round(root.snapshot.cpu) + "%" : "—"
              detail: root.snapshot.temperature >= 0 ? Math.round(root.snapshot.temperature) + "°C" : "Temperature unavailable"
              ratio: root.snapshot.cpu / 100
              warning: root.health.cpuWarning || root.health.cpuTemperatureWarning
              critical: root.health.cpuCritical || root.health.cpuTemperatureCritical
            }

            MetricCard {
              width: (parent.width - parent.spacing) / 2
              title: "MEMORY"
              value: root.hasSample ? Math.round(root.snapshot.memoryPercent) + "%" : "—"
              detail: root.hasSample
                ? Model.formatBytes(root.snapshot.memoryUsedBytes) + " / " + Model.formatBytes(root.snapshot.memoryTotalBytes)
                : "Waiting for sample"
              ratio: root.snapshot.memoryPercent / 100
              warning: root.health.memoryWarning
              critical: root.health.memoryCritical
            }
          }

          Column {
            width: parent.width
            spacing: Style.space(10)

            GridLayout {
              id: gpuGrid
              visible: root.snapshot.gpus.length > 0
              width: parent.width
              columns: root.snapshot.gpus.length === 1 ? 1 : 2
              columnSpacing: Style.space(10)
              rowSpacing: Style.space(10)

              Repeater {
                model: root.displayGpus

                MetricCard {
                  required property var modelData
                  Layout.fillWidth: true
                  Layout.fillHeight: true
                  Layout.preferredWidth: (gpuGrid.width - gpuGrid.columnSpacing * (gpuGrid.columns - 1)) / gpuGrid.columns
                  title: Model.gpuName(modelData)
                  value: root.gpuCurrent && modelData.usage !== null ? Math.round(modelData.usage) + "%" : "—"
                  detail: root.gpuCurrent ? Model.gpuDetail(modelData)
                    : root.gpuSampleState === "loading" ? "Waiting for GPU sample"
                    : root.gpuSampleState === "error" ? "GPU data unavailable" : "GPU reading out of date"
                  tooltip: root.gpuCurrent ? Model.gpuTooltip(modelData)
                    : (root.gpuError !== "" ? root.gpuError : "GPU reading out of date")
                  ratio: root.gpuCurrent && modelData.usage !== null ? modelData.usage / 100 : 0
                  warning: root.gpuCurrent && modelData.temperature !== null && modelData.temperature >= Model.THRESHOLDS.gpuTemperature.warning
                  critical: root.gpuCurrent && modelData.temperature !== null && modelData.temperature >= Model.THRESHOLDS.gpuTemperature.critical
                }
              }
            }

            MetricCard {
              visible: root.snapshot.gpus.length === 0
              width: parent.width
              title: "GPU"
              value: "—"
              detail: root.gpuCurrent && root.snapshot.gpuScanned ? "No graphics device detected"
                : root.gpuSampleState === "loading" ? "Waiting for GPU sample"
                : root.gpuSampleState === "error" ? "GPU data unavailable" : "GPU reading out of date"
            }

            MetricCard {
              width: parent.width
              title: "STORAGE"
              value: root.snapshot.disk && root.snapshot.disk.total > 0
                ? Math.round(root.snapshot.disk.used * 100 / root.snapshot.disk.total) + "%" : "—"
              detail: root.snapshot.disk
                ? (root.snapshot.disk.total > 0
                    ? Model.formatBytes(root.snapshot.disk.used) + " / " + Model.formatBytes(root.snapshot.disk.total)
                    : "Capacity unavailable")
                  + "\nR " + Model.formatBytes(root.snapshot.disk.readRate) + "/s · W " + Model.formatBytes(root.snapshot.disk.writeRate) + "/s"
                : "Unavailable"
              ratio: root.snapshot.disk && root.snapshot.disk.total > 0 ? root.snapshot.disk.used / root.snapshot.disk.total : 0
              warning: root.health.storageWarning
              critical: root.health.storageCritical
            }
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
              text: root.sampleState === "current" ? "No processes found"
                : root.sampleState === "loading" ? "Collecting process activity…" : "Process list out of date"
              color: Qt.darker(root.foreground, 1.4)
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              horizontalAlignment: Text.AlignHCenter
              topPadding: Style.space(10)
              bottomPadding: Style.space(10)
            }
          }

          Button {
            visible: root.btopAvailable
            width: parent.width
            text: "Open full activity monitor"
            iconText: "󰍛"
            bordered: true
            hasCursor: root.cursorActive && root.focusSection === "action"
            foreground: root.foreground
            fontFamily: root.fontFamily
            onHovered: function(hovered) { if (hovered) { root.cursorActive = true; root.focusSection = "action" } }
            onClicked: root.openBtop()
          }
        }
      }
    }
  }

  component MetricCard: BorderSurface {
    id: metricCard
    property string title: ""
    property string value: ""
    property string detail: ""
    property string tooltip: ""
    property real ratio: 0
    property bool warning: false
    property bool critical: false
    readonly property bool alerting: warning || critical

    implicitHeight: metricContent.implicitHeight + Style.space(20)
    color: Style.selectedFillFor(root.foreground, Commons.Color.accent)
    borderSpec: Border.controlSpec("normal", root.foreground, Commons.Color.accent)
    radius: Style.cornerRadius

    Column {
      id: metricContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(4)

      Text {
        width: parent.width
        text: title
        textFormat: Text.PlainText
        color: Qt.darker(root.foreground, 1.4)
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        elide: Text.ElideRight

        MouseArea {
          id: metricTitleHover
          anchors.fill: parent
          hoverEnabled: true
          acceptedButtons: Qt.NoButton
        }

        PanelToolTip {
          visible: metricCard.tooltip !== "" && metricTitleHover.containsMouse
          text: metricCard.tooltip
          panelForeground: root.foreground
          fontFamily: root.fontFamily
        }
      }

      Text {
        text: value
        color: alerting ? root.urgent : root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
        font.bold: true
      }

      Rectangle {
        width: parent.width
        height: Math.max(Style.space(4), 3)
        radius: height / 2
        color: Style.hoverFillFor(root.foreground, Commons.Color.accent)

        Rectangle {
          width: parent.width * Math.max(0, Math.min(1, ratio))
          height: parent.height
          radius: parent.radius
          color: alerting ? root.urgent : root.foreground
          Behavior on width { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
        }
      }

      Text {
        width: parent.width
        text: detail
        textFormat: Text.PlainText
        color: Qt.darker(root.foreground, 1.35)
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
        maximumLineCount: 2
        elide: Text.ElideRight
      }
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

    Text {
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
        text: process.name
        textFormat: Text.PlainText
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
        elide: Text.ElideRight
      }
      Text {
        text: "PID " + process.pid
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
