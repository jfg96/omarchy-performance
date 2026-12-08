import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model

// One Performance sampler per shell session, not one per monitor.
//
// The bar builds its widgets once per screen, so collectors owned by the widget
// ran once per monitor: every screen read /proc on its own timer and kept its
// own snapshot, and every widget registered the `oma.performance` IPC target,
// which only one registration can own.
//
// The shell loads a `service` kind exactly once, so the collectors, their
// samples and the IPC target live here. Each bar widget is a view onto this
// object and owns nothing but its own cursor, sort order and popup.
Item {
  id: root

  // Injected by the shell when the service is created.
  property var shell: null
  property var manifest: null

  readonly property string manifestPluginId: "oma.performance"
  readonly property string metadataSourceDir: manifest && manifest.__sourceDir
    ? String(manifest.__sourceDir)
    : ""
  readonly property string pluginDir: metadataSourceDir !== ""
    ? metadataSourceDir
    : (Quickshell.env("HOME") || "") + "/.config/omarchy/plugins/" + manifestPluginId

  property var previousSystemRaw: null
  property var previousGpuActivityRaw: null
  property var gpuActivity: []
  property real lastGpuActivityAt: 0
  property string gpuActivityError: ""
  property bool gpuActivityWarming: true
  property real lastSystemSampleAt: 0
  property real lastGpuSampleAt: 0
  property real nowMs: Date.now()
  property string systemError: ""
  property string gpuError: ""
  property bool systemRefreshPending: false

  // A closed panel only needs the figures behind the bar icon and its
  // tooltip. Between full samples it reads them from /proc and the files the
  // last full sample named, without starting a process; the full collector
  // still runs every minute for disk capacity, the sensor and process
  // baselines, and on every tick while a popup is open.
  readonly property int fullSampleIntervalMs: 60000
  property real lastFullSampleAt: 0
  property var lightCache: null
  property bool btopAvailable: false
  // The last minute of CPU usage, shared by every monitor's popup. Kept while
  // closed too, so a popup opens on a minute of history.
  readonly property int historyWindowMs: 60000
  property var cpuHistory: []
  property var snapshot: ({
    cpu: 0, temperature: -1, memoryUsedBytes: 0, memoryTotalBytes: 0,
    memoryPercent: 0, uptime: 0, disk: null, gpus: [], gpuScanned: false, processes: []
  })

  // Fast sampling and GPU collection follow the open popups. There is one
  // popup per monitor, so the views are counted rather than tracked as a flag:
  // closing one monitor's popup must not slow down another that is still open.
  property int openViewCount: 0
  readonly property bool anyViewOpen: openViewCount > 0

  readonly property int systemIntervalMs: anyViewOpen ? 1500 : 8000
  readonly property int gpuIntervalMs: 4000
  readonly property string sampleState: Model.sampleState(lastSystemSampleAt, nowMs, systemIntervalMs, systemError !== "")
  readonly property string gpuSampleState: Model.sampleState(lastGpuSampleAt, nowMs, gpuIntervalMs, gpuError !== "")
  readonly property string gpuActivityState: Model.sampleState(lastGpuActivityAt, nowMs, gpuIntervalMs, gpuActivityError !== "")
  readonly property var displayGpus: Model.mergeGpuActivity(snapshot.gpus, gpuActivity,
    gpuActivityState, gpuActivityWarming && gpuActivityError === "")
  readonly property bool gpuCurrent: gpuSampleState === "current"
  readonly property var health: Model.status(snapshot.cpu, snapshot.memoryPercent, snapshot.temperature,
    gpuCurrent ? snapshot.gpus : [], snapshot.disk)
  readonly property bool hasSample: lastSystemSampleAt > 0

  // Opening a popup is still the widget's job, so the IPC calls are handed
  // back to the shell, which routes them through the bar to the focused
  // monitor rather than to whichever widget had claimed the target.
  function summonView(action) {
    if (!shell || typeof shell[action] !== "function") return "unknown"
    return shell[action](manifestPluginId, "{}") === false ? "unknown" : "ok"
  }

  IpcHandler {
    target: "oma.performance"
    function open(): string { return root.summonView("summon") }
    function show(): string { return root.summonView("summon") }
    function close(): string { return root.summonView("hide") }
    function hide(): string { return root.summonView("hide") }
    function toggle(): string { return root.summonView("toggle") }
  }

  function viewOpened() {
    openViewCount++
    // A cancelled warm-up needs a fresh baseline when a popup opens again.
    if (openViewCount === 1 && gpuActivityWarming) previousGpuActivityRaw = null
    refresh()
  }

  function viewClosed() {
    if (openViewCount > 0) openViewCount--
    if (openViewCount > 0) return
    gpuWarmupTimer.stop()
    if (gpuActivityWarming) previousGpuActivityRaw = null
  }

  function refreshSystem() {
    if (systemCollector.running) { systemRefreshPending = true; return }
    if (anyViewOpen || !lightCache || Date.now() - lastFullSampleAt >= fullSampleIntervalMs) {
      systemCollector.running = true
      return
    }
    sampleLight()
  }

  function sampleLight() {
    statFile.reload()
    meminfoFile.reload()
    uptimeFile.reload()
    loadavgFile.reload()
    if (temperatureFile.path !== "") temperatureFile.reload()
    if (blockStatFile.path !== "") blockStatFile.reload()
    var raw = Model.lightSample(statFile.text(), meminfoFile.text(), uptimeFile.text(),
      temperatureFile.path !== "" ? temperatureFile.text() : "",
      blockStatFile.path !== "" ? blockStatFile.text() : "", lightCache, loadavgFile.text())
    if (raw === "" || !applySystemSample(raw)) systemError = "System files could not be read"
  }

  function refreshGpu() {
    if (!anyViewOpen) return
    if (!gpuCollector.running) gpuCollector.running = true
    refreshGpuActivity()
  }

  function refreshGpuActivity() {
    if (!anyViewOpen || gpuActivityCollector.running || gpuWarmupTimer.running) return
    if (lastGpuActivityAt > 0 && Date.now() - lastGpuActivityAt > gpuIntervalMs * 3) {
      previousGpuActivityRaw = null
      gpuActivity = []
      gpuActivityWarming = true
    }
    gpuActivityCollector.running = true
  }

  function failGpuActivity(message) {
    gpuActivityError = message
    previousGpuActivityRaw = null
    gpuActivityWarming = false
    gpuWarmupTimer.stop()
  }

  function applyGpuActivitySample(raw) {
    var sampledAt = Date.now()
    var first = previousGpuActivityRaw === null
    var elapsed = first ? 0 : (sampledAt - lastGpuActivityAt) / 1000
    var next = Model.buildGpuActivitySnapshot(raw, previousGpuActivityRaw, elapsed)
    if (!next) return false
    previousGpuActivityRaw = next.raw
    gpuActivity = next.gpus
    lastGpuActivityAt = sampledAt
    nowMs = sampledAt
    gpuActivityError = ""
    gpuActivityWarming = first && next.raw.gpuClients.length > 0
    if (anyViewOpen && gpuActivityWarming) gpuWarmupTimer.restart()
    return true
  }

  function refresh() {
    refreshSystem()
    refreshGpu()
  }

  function applySystemSample(raw) {
    var next = Model.buildSnapshot(raw, previousSystemRaw)
    if (!next) {
      systemError = "System collector returned an invalid sample"
      return false
    }
    // The first reading has no CPU delta to report.
    if (previousSystemRaw) cpuHistory = Model.pushHistory(cpuHistory, Date.now(), next.cpu, historyWindowMs + 10000)
    previousSystemRaw = next.raw
    if (next.raw.full) {
      lastFullSampleAt = Date.now()
      lightCache = {
        pageSize: next.raw.system.pageSize,
        temperaturePath: next.raw.paths.temperature,
        blockStatPath: next.raw.paths.blockStat,
        disk: next.raw.disk
      }
    }
    next.gpus = snapshot.gpus
    next.gpuScanned = snapshot.gpuScanned
    snapshot = next
    lastSystemSampleAt = Date.now()
    nowMs = lastSystemSampleAt
    systemError = ""
    return true
  }

  function applyGpuSample(raw) {
    var sampledAt = Date.now()
    var next = Model.buildGpuSnapshot(raw, null, 0)
    if (!next) {
      gpuError = "GPU collector returned an invalid sample"
      return false
    }
    snapshot = Object.assign({}, snapshot, {
      gpus: Model.keepGpuNames(next.gpus, snapshot.gpus), gpuScanned: next.gpuScanned
    })
    lastGpuSampleAt = sampledAt
    nowMs = sampledAt
    gpuError = ""
    return true
  }

  Process {
    command: ["bash", "-c", "command -v btop >/dev/null && command -v omarchy-launch-or-focus-tui >/dev/null"]
    running: true
    onExited: function(code) { root.btopAvailable = code === 0 }
  }

  Process {
    id: systemCollector
    property bool launched: false
    property bool outputReady: false
    property string outputText: ""
    property int runId: 0
    command: [root.pluginDir + "/collect.sh"]
    running: false
    onStarted: launched = true
    onRunningChanged: {
      if (running) { launched = false; outputReady = false; outputText = ""; runId++; return }
      if (!launched) root.systemError = "System collector could not start"
    }
    onExited: function(code) {
      var finishedRun = runId
      Qt.callLater(function() {
        if (finishedRun !== systemCollector.runId) return
        if (code !== 0) root.systemError = "System collector exited with code " + code
        else if (!systemCollector.outputReady || !root.applySystemSample(systemCollector.outputText))
          root.systemError = "System collector returned no valid sample"
        if (root.systemRefreshPending) {
          root.systemRefreshPending = false
          root.refreshSystem()
        }
      })
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: { systemCollector.outputText = text; systemCollector.outputReady = true }
    }
  }

  Process {
    id: gpuCollector
    property bool launched: false
    property bool outputReady: false
    property string outputText: ""
    property int runId: 0
    // Device telemetry is independent of the DRM activity timeout.
    command: ["timeout", "--signal=TERM", "--kill-after=1s", "2s", root.pluginDir + "/collect-gpu.sh"]
    running: false
    onStarted: launched = true
    onRunningChanged: {
      if (running) { launched = false; outputReady = false; outputText = ""; runId++; return }
      if (!launched) root.gpuError = "GPU collector could not start"
    }
    onExited: function(code) {
      var finishedRun = runId
      Qt.callLater(function() {
        if (finishedRun !== gpuCollector.runId) return
        if (code === 124) root.gpuError = "GPU sample timed out"
        else if (code !== 0) root.gpuError = "GPU collector exited with code " + code
        else if (!gpuCollector.outputReady || !root.applyGpuSample(gpuCollector.outputText))
          root.gpuError = "GPU collector returned no valid sample"
      })
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: { gpuCollector.outputText = text; gpuCollector.outputReady = true }
    }
  }

  Process {
    id: gpuActivityCollector
    property bool launched: false
    property bool outputReady: false
    property string outputText: ""
    property int runId: 0
    // Activity failures must not invalidate device telemetry.
    command: ["timeout", "--signal=TERM", "--kill-after=1s", "2s", root.pluginDir + "/collect-gpu-activity.sh"]
    running: false
    onStarted: launched = true
    onRunningChanged: {
      if (running) { launched = false; outputReady = false; outputText = ""; runId++; return }
      if (!launched) root.failGpuActivity("GPU collector could not start")
    }
    onExited: function(code) {
      var finishedRun = runId
      Qt.callLater(function() {
        if (finishedRun !== gpuActivityCollector.runId) return
        if (code === 124) root.failGpuActivity("GPU sample timed out")
        else if (code !== 0) root.failGpuActivity("GPU collector exited with code " + code)
        else if (!gpuActivityCollector.outputReady || !root.applyGpuActivitySample(gpuActivityCollector.outputText))
          root.failGpuActivity("GPU collector returned no valid sample")
      })
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: { gpuActivityCollector.outputText = text; gpuActivityCollector.outputReady = true }
    }
  }

  Timer {
    id: gpuWarmupTimer
    interval: 400
    repeat: false
    onTriggered: root.refreshGpuActivity()
  }

  Timer {
    interval: root.systemIntervalMs
    running: true
    repeat: true
    onTriggered: root.refreshSystem()
  }

  Timer {
    interval: root.gpuIntervalMs
    running: root.anyViewOpen
    repeat: true
    onTriggered: root.refreshGpu()
  }

  Timer {
    interval: 1000
    running: true
    repeat: true
    onTriggered: root.nowMs = Date.now()
  }

  FileView { id: statFile; path: "/proc/stat"; blockAllReads: true; printErrors: false }
  FileView { id: meminfoFile; path: "/proc/meminfo"; blockAllReads: true; printErrors: false }
  FileView { id: uptimeFile; path: "/proc/uptime"; blockAllReads: true; printErrors: false }
  FileView { id: loadavgFile; path: "/proc/loadavg"; blockAllReads: true; printErrors: false }
  FileView { id: temperatureFile; path: root.lightCache ? root.lightCache.temperaturePath : ""; blockAllReads: true; printErrors: false }
  FileView { id: blockStatFile; path: root.lightCache ? root.lightCache.blockStatPath : ""; blockAllReads: true; printErrors: false }

  Component.onCompleted: refreshSystem()
}
