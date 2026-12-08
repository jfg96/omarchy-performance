.pragma library

var THRESHOLDS = {
  cpu: { warning: 80, critical: 95 },
  cpuTemperature: { warning: 85, critical: 95 },
  memory: { warning: 85, critical: 95 },
  gpuTemperature: { warning: 82, critical: 90 },
  storage: { warning: 90, critical: 97 }
}

function number(value, fallback) {
  var parsed = Number(value)
  return isFinite(parsed) ? parsed : (fallback === undefined ? 0 : fallback)
}

function optionalNumber(value) {
  if (value === undefined || value === null || value === "" || value === "-") return null
  var parsed = Number(value)
  return isFinite(parsed) && parsed >= 0 ? parsed : null
}

function clamp(value, low, high) {
  return Math.max(low, Math.min(high, value))
}

function parse(raw) {
  var result = { system: {}, disk: null, gpus: [], gpuClients: [], gpuScanned: false, processes: [], validSystem: false, full: false, paths: null, memory: null, load: null }
  var gpuClientIndex = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var parts = lines[i].split("\t")
    if (parts[0] === "SYSTEM" && parts.length >= 9) {
      result.system = {
        total: number(parts[1]), idle: number(parts[2]), memTotalKb: number(parts[3]),
        memAvailableKb: number(parts[4]), uptime: number(parts[5]),
        tempMilli: number(parts[6]), cpuCount: Math.max(1, number(parts[7], 1)),
        pageSize: Math.max(1, number(parts[8], 4096))
      }
      result.validSystem = isFinite(Number(parts[1])) && isFinite(Number(parts[2]))
        && isFinite(Number(parts[3])) && Number(parts[3]) > 0
        && isFinite(Number(parts[4])) && Number(parts[4]) >= 0
        && isFinite(Number(parts[5])) && Number(parts[5]) >= 0
        && isFinite(Number(parts[6]))
        && isFinite(Number(parts[7])) && Number(parts[7]) >= 1
        && isFinite(Number(parts[8])) && Number(parts[8]) >= 1
    } else if (parts[0] === "MEMX" && parts.length >= 4) {
      result.memory = { cachedKb: optionalNumber(parts[1]), swapTotalKb: optionalNumber(parts[2]), swapFreeKb: optionalNumber(parts[3]) }
    } else if (parts[0] === "LOAD" && parts.length >= 4) {
      var load = [optionalNumber(parts[1]), optionalNumber(parts[2]), optionalNumber(parts[3])]
      result.load = load.indexOf(null) === -1 ? load : null
    } else if (parts[0] === "PATHS") {
      result.full = true
      result.paths = { temperature: parts[1] || "", blockStat: parts[2] || "" }
    } else if (parts[0] === "DISK") {
      result.disk = {
        mount: parts[1], total: number(parts[2]), used: number(parts[3]), available: number(parts[4]),
        readSectors: number(parts[5]), writeSectors: number(parts[6])
      }
    } else if (parts[0] === "GPU_SCAN") {
      result.gpuScanned = true
    } else if (parts[0] === "GPU2" && parts.length >= 8) {
      var usage = optionalNumber(parts[4])
      var temperature = optionalNumber(parts[7])
      result.gpus.push({
        id: parts[1], vendor: parts[2], name: parts[3],
        usage: usage !== null && usage <= 100 ? usage : null,
        memoryUsedBytes: optionalNumber(parts[5]),
        memoryTotalBytes: optionalNumber(parts[6]),
        temperature: temperature !== null && temperature <= 125 ? temperature : null,
        asleep: parts[8] === "suspended"
      })
    } else if (parts[0] === "GPUCLIENT" && parts.length >= 6) {
      var busyNs = optionalNumber(parts[4])
      var capacity = optionalNumber(parts[5])
      if (busyNs !== null && capacity !== null && capacity >= 1) {
        var clientId = parts[1] + "/" + parts[2] + "/" + parts[3]
        var clientRecord = {
          id: clientId,
          gpuId: parts[1], engine: parts[3], busyNs: busyNs, capacity: capacity
        }
        if (gpuClientIndex[clientId] === undefined) {
          gpuClientIndex[clientId] = result.gpuClients.length
          result.gpuClients.push(clientRecord)
        } else if (busyNs > result.gpuClients[gpuClientIndex[clientId]].busyNs) {
          result.gpuClients[gpuClientIndex[clientId]] = clientRecord
        }
      }
    } else if (parts[0] === "PROC" && parts.length >= 6) {
      result.processes.push({
        pid: number(parts[1]), name: parts[2], ticks: number(parts[3]),
        starttime: parts[4], rssPages: number(parts[5])
      })
    }
  }
  return result
}

function deriveGpus(current, previous, sampleSeconds) {
  var previousGpuClients = {}
  if (previous && previous.gpuClients) {
    for (var g = 0; g < previous.gpuClients.length; g++)
      previousGpuClients[previous.gpuClients[g].id] = previous.gpuClients[g]
  }
  var busyByEngine = {}
  for (var c = 0; c < current.gpuClients.length; c++) {
    var client = current.gpuClients[c]
    var oldClient = previousGpuClients[client.id]
    if (!oldClient || sampleSeconds <= 0) continue
    if (client.busyNs < oldClient.busyNs) {
      // The DRM ABI permits temporary counter regression. Preserve the last
      // high-water mark until the driver catches up.
      client.busyNs = oldClient.busyNs
      continue
    }
    var deltaNs = client.busyNs - oldClient.busyNs
    // A client cannot occupy more than its engine capacity over this interval.
    // A larger jump can follow a reused ID or a delayed counter update.
    if (deltaNs > sampleSeconds * 1e9 * client.capacity * 1.1) {
      client.busyNs = oldClient.busyNs
      continue
    }
    var engineId = client.gpuId + "/" + client.engine
    busyByEngine[engineId] = (busyByEngine[engineId] || 0)
      + deltaNs / client.capacity
  }
  for (var gpuIndex = 0; gpuIndex < current.gpus.length; gpuIndex++) {
    var gpu = current.gpus[gpuIndex]
    if (gpu.asleep) {
      // A powered-down GPU is idle by definition; waking it to ask would not be.
      gpu.usage = 0
      gpu.usageSource = "asleep"
      continue
    }
    gpu.usageSource = gpu.usage !== null ? "device" : "unavailable"
    if (gpu.usage !== null || sampleSeconds <= 0) continue
    var peakBusy = -1
    for (var key in busyByEngine) {
      if (key.indexOf(gpu.id + "/") === 0 && busyByEngine[key] > peakBusy)
        peakBusy = busyByEngine[key]
    }
    if (peakBusy >= 0) {
      gpu.usage = clamp(peakBusy * 100 / (sampleSeconds * 1e9), 0, 100)
      gpu.usageSource = "clients"
    }
  }
  return orderGpus(current.gpus)
}

function buildGpuSnapshot(raw, previous, sampleSeconds) {
  var current = parse(raw)
  if (!current.gpuScanned) return null
  return {
    raw: current,
    gpus: deriveGpus(current, previous, Math.max(0, number(sampleSeconds))),
    gpuScanned: true
  }
}

// A sleeping GPU only has its PCI ID name. Keep the driver's name from an
// earlier awake sample so the card title does not change with power state.
function keepGpuNames(gpus, previousGpus) {
  var names = {}
  ;(previousGpus || []).forEach(function(gpu) { names[gpu.id] = gpu.name })
  return gpus.map(function(gpu) {
    if (!gpu.asleep || !names[gpu.id]) return gpu
    return Object.assign({}, gpu, { name: names[gpu.id] })
  })
}

// Activity owns its own counter history; device refreshes never advance it.
function buildGpuActivitySnapshot(raw, previous, sampleSeconds) {
  if (String(raw).split("\n").indexOf("GPU_ACTIVITY") < 0) return null
  var current = parse(raw)
  var ids = {}
  current.gpuClients.forEach(function(client) { ids[client.gpuId] = true })
  current.gpus = Object.keys(ids).map(function(id) { return { id: id, usage: null } })
  return { raw: current, gpus: deriveGpus(current, previous, Math.max(0, number(sampleSeconds))) }
}

function mergeGpuActivity(devices, activity, state, pending) {
  return devices.map(function(device) {
    var gpu = Object.assign({}, device)
    if (gpu.usage !== null) return gpu
    var match = activity.find(function(item) { return item.id === gpu.id })
    if (state === "current" && match && match.usage !== null) {
      gpu.usage = match.usage
      gpu.usageSource = "clients"
    } else {
      gpu.usageSource = pending ? "pending" : "unavailable"
    }
    return gpu
  })
}

function buildSnapshot(raw, previous) {
  var current = parse(raw)
  if (!current.validSystem) return null
  var system = current.system
  var totalDelta = previous && previous.system ? system.total - previous.system.total : 0
  var idleDelta = previous && previous.system ? system.idle - previous.system.idle : 0
  var cpuPercent = totalDelta > 0 ? clamp((totalDelta - idleDelta) * 100 / totalDelta, 0, 100) : 0
  var memoryUsedKb = Math.max(0, system.memTotalKb - system.memAvailableKb)
  var memoryPercent = system.memTotalKb > 0 ? clamp(memoryUsedKb * 100 / system.memTotalKb, 0, 100) : 0
  var sampleSeconds = previous && previous.system ? system.uptime - previous.system.uptime : 0
  if (current.disk) {
    var oldDisk = previous ? previous.disk : null
    current.disk.readRate = oldDisk && sampleSeconds > 0
      ? Math.max(0, current.disk.readSectors - oldDisk.readSectors) * 512 / sampleSeconds : 0
    current.disk.writeRate = oldDisk && sampleSeconds > 0
      ? Math.max(0, current.disk.writeSectors - oldDisk.writeSectors) * 512 / sampleSeconds : 0
  }
  // A light sample carries no processes. Process CPU is measured against the
  // last sample that had them, over the CPU time that has passed since.
  var base = processBase(previous)
  current.processBase = current.processes.length > 0 ? null : base
  var processTotalDelta = base ? system.total - base.total : 0
  var previousProcesses = {}
  if (base) {
    for (var p = 0; p < base.processes.length; p++) {
      var previousProcess = base.processes[p]
      previousProcesses[previousProcess.pid] = previousProcess
    }
  }
  var rows = []
  for (var i = 0; i < current.processes.length; i++) {
    var proc = current.processes[i]
    var oldProcess = previousProcesses[proc.pid]
    var sameInstance = oldProcess && oldProcess.starttime === proc.starttime
    var procDelta = sameInstance ? Math.max(0, proc.ticks - oldProcess.ticks) : 0
    var procCpu = processTotalDelta > 0 ? clamp(procDelta * system.cpuCount * 100 / processTotalDelta, 0, system.cpuCount * 100) : 0
    rows.push({
      pid: proc.pid, name: proc.name,
      cpu: procCpu,
      cpuTopPercent: procCpu,
      cpuTotalPercent: procCpu / system.cpuCount,
      cpuEquivalent: procCpu / 100,
      memoryBytes: proc.rssPages * system.pageSize,
      memoryPercent: system.memTotalKb > 0 ? clamp(proc.rssPages * system.pageSize * 100 / (system.memTotalKb * 1024), 0, 100) : 0
    })
  }
  return {
    raw: current,
    cpu: cpuPercent,
    temperature: system.tempMilli > 0 ? system.tempMilli / 1000 : -1,
    memoryUsedBytes: memoryUsedKb * 1024,
    memoryTotalBytes: system.memTotalKb * 1024,
    memoryPercent: memoryPercent,
    cpuCount: system.cpuCount,
    load: current.load,
    cachedBytes: current.memory && current.memory.cachedKb !== null ? current.memory.cachedKb * 1024 : null,
    swapTotalBytes: current.memory && current.memory.swapTotalKb !== null ? current.memory.swapTotalKb * 1024 : null,
    swapUsedBytes: current.memory && current.memory.swapTotalKb !== null && current.memory.swapFreeKb !== null
      ? Math.max(0, current.memory.swapTotalKb - current.memory.swapFreeKb) * 1024 : null,
    uptime: system.uptime,
    disk: current.disk,
    gpus: deriveGpus(current, previous, sampleSeconds),
    gpuScanned: current.gpuScanned,
    processes: rows,
    hasProcesses: current.processes.length > 0
  }
}

function processBase(raw) {
  if (!raw) return null
  if (raw.processes && raw.processes.length > 0) return { processes: raw.processes, total: raw.system.total }
  return raw.processBase || null
}

// Builds the collector's SYSTEM and DISK records from files the shell read
// itself, so a closed panel samples without starting a process. Disk capacity
// and the page size come from the last full sample; the rest is read now.
function lightSample(stat, meminfo, uptime, temperature, blockStat, cached, loadavg) {
  var total = 0, idle = 0, cpuCount = 0, found = false
  var statLines = String(stat || "").split("\n")
  for (var i = 0; i < statLines.length; i++) {
    var fields = statLines[i].trim().split(/\s+/)
    if (fields[0] === "cpu") {
      for (var f = 1; f <= 8; f++) total += number(fields[f])
      idle = number(fields[4]) + number(fields[5])
      found = true
    } else if (/^cpu[0-9]+$/.test(fields[0])) {
      cpuCount++
    }
  }
  var memTotal = 0, memAvailable = 0, memCached = "-", swapTotal = "-", swapFree = "-"
  var memLines = String(meminfo || "").split("\n")
  for (var m = 0; m < memLines.length; m++) {
    var mem = memLines[m].trim().split(/\s+/)
    if (mem[0] === "MemTotal:") memTotal = number(mem[1])
    else if (mem[0] === "MemAvailable:") memAvailable = number(mem[1])
    else if (mem[0] === "Cached:") memCached = number(mem[1])
    else if (mem[0] === "SwapTotal:") swapTotal = number(mem[1])
    else if (mem[0] === "SwapFree:") swapFree = number(mem[1])
  }
  if (!found || memTotal <= 0) return ""
  var up = number(String(uptime || "").trim().split(/\s+/)[0])
  var temp = Math.round(number(String(temperature || "").trim()))
  if (temp < 1000 || temp > 125000) temp = 0
  var lines = ["SYSTEM\t" + [total, idle, memTotal, memAvailable, up, temp,
    Math.max(1, cpuCount), cached && cached.pageSize ? cached.pageSize : 4096].join("\t"),
    "MEMX\t" + [memCached, swapTotal, swapFree].join("\t")]
  var loads = String(loadavg || "").trim().split(/\s+/)
  if (loads.length >= 3) lines.push("LOAD\t" + loads.slice(0, 3).join("\t"))
  if (cached && cached.disk) {
    // Without readable counters keep the full sample's, so neither this
    // sample nor the next full one reports a jump that never happened.
    var sectors = String(blockStat || "").trim().split(/\s+/)
    var readable = sectors.length > 6
    lines.push("DISK\t" + [cached.disk.mount, cached.disk.total, cached.disk.used, cached.disk.available,
      readable ? number(sectors[2]) : cached.disk.readSectors,
      readable ? number(sectors[6]) : cached.disk.writeSectors].join("\t"))
  }
  return lines.join("\n")
}

// Keep the last reading visible after a failure, but never present it as live.
function sampleState(lastSampleAt, now, intervalMs, failed) {
  if (!lastSampleAt) return failed ? "error" : "loading"
  if (failed || now - lastSampleAt > Math.max(5000, intervalMs * 3)) return "stale"
  return "current"
}

function topProcesses(rows, criterion, limit) {
  var copy = (rows || []).slice()
  copy.sort(function(a, b) {
    var delta = criterion === "memory" ? b.memoryBytes - a.memoryBytes : b.cpuTopPercent - a.cpuTopPercent
    return delta !== 0 ? delta : a.pid - b.pid
  })
  return copy.slice(0, limit || 5)
}

function formatBytes(value) {
  var bytes = Math.max(0, number(value))
  var units = ["B", "KiB", "MiB", "GiB", "TiB"]
  var index = 0
  while (bytes >= 1024 && index < units.length - 1) { bytes /= 1024; index++ }
  var digits = index >= 3 ? 1 : (index === 2 && bytes < 10 ? 1 : 0)
  return bytes.toFixed(digits) + " " + units[index]
}

function gpuName(gpu) {
  var raw = String(gpu.name || "").trim()
  if (gpu.vendor === "NVIDIA") {
    var bracket = raw.match(/\[([^\]]+)\]/)
    if (bracket) return bracket[1].replace(/\s+(?:Max-Q\s*)?\/\s*Mobile$/i, "")
    var nvidia = raw.replace(/^(NVIDIA(?: Corporation)?\s+)+/i, "")
    return nvidia.replace(/\s+Laptop GPU$/i, "") || raw
  }
  if (gpu.vendor === "Intel") {
    var intel = raw.replace(/^Intel(?: Corporation)?\s+/i, "")
    var family = intel.match(/\b(UHD Graphics(?: \d+)?|Iris Xe Graphics|Arc(?: \w+)? Graphics)\b/i)
    return family ? "Intel " + family[1] : "Intel " + intel
  }
  if (gpu.vendor === "AMD")
    return raw.replace(/^(?:Advanced Micro Devices, Inc\.\s*(?:\[AMD\/ATI\]\s*)?|AMD\s+)/i, "") || raw
  return raw
}

function orderGpus(gpus) {
  function rank(gpu) {
    if (gpu.vendor === "NVIDIA" || gpu.vendor === "AMD" || gpu.memoryTotalBytes > 0) return 0
    if (gpu.vendor === "Intel") return 1
    return 2
  }
  var sorted = (gpus || []).slice()
  sorted.sort(function(a, b) {
    var rankDelta = rank(a) - rank(b)
    return rankDelta || String(a.id).localeCompare(String(b.id))
  })
  return sorted
}

// What a GPU's reading is, or why it has none, shown under its bar.
function gpuNote(gpu) {
  if (gpu.usageSource === "asleep") return "Sleeping to save power"
  if (gpu.usageSource === "pending") return "Calculating activity…"
  if (gpu.usage === null) return "Visible activity unavailable"
  if (gpu.usageSource === "clients") return "Visible app activity"
  return ""
}

// A GPU's details as label/value pairs. A sleeping GPU is not measured, and a
// value the driver does not expose is left out rather than shown as zero.
function gpuPairs(gpu) {
  if (gpu.usageSource === "asleep") return []
  var pairs = []
  if (gpu.memoryUsedBytes !== null && gpu.memoryTotalBytes !== null && gpu.memoryTotalBytes > 0)
    pairs.push({ label: "VRAM", value: formatBytes(gpu.memoryUsedBytes) + " / " + formatBytes(gpu.memoryTotalBytes) })
  if (gpu.temperature !== null)
    pairs.push({ label: "Temperature", value: Math.round(gpu.temperature) + "°C",
      level: gpu.temperature >= THRESHOLDS.gpuTemperature.critical ? 2
        : gpu.temperature >= THRESHOLDS.gpuTemperature.warning ? 1 : 0 })
  return pairs
}

function gpuTooltip(gpu) {
  if (gpu.usageSource === "asleep")
    return "The GPU is powered down because nothing is using it. It is not woken up to be measured"
  if (gpu.usageSource === "pending") return "Calculating visible app activity from two samples"
  if (gpu.usageSource === "clients")
    return "Visible app activity: busiest readable DRM engine, not total GPU utilization"
  if (gpu.usageSource === "device") return "Device utilization reported by the GPU driver"
  return "GPU utilization is not exposed by this driver"
}

function formatUptime(seconds) {
  var total = Math.max(0, Math.floor(number(seconds)))
  var days = Math.floor(total / 86400)
  var hours = Math.floor((total % 86400) / 3600)
  var minutes = Math.floor((total % 3600) / 60)
  if (days > 0) return days + "d " + hours + "h"
  if (hours > 0) return hours + "h " + minutes + "m"
  return minutes + "m"
}

function status(cpu, memory, temperature, gpus, disk) {
  var gpuTemperature = -1
  for (var i = 0; i < (gpus || []).length; i++) {
    if (gpus[i].temperature !== null && gpus[i].temperature > gpuTemperature)
      gpuTemperature = gpus[i].temperature
  }
  var diskUsage = disk && disk.total > 0 ? disk.used * 100 / disk.total : 0
  var health = {
    title: "Running smoothly",
    level: 0,
    cpuWarning: cpu >= THRESHOLDS.cpu.warning,
    cpuCritical: cpu >= THRESHOLDS.cpu.critical,
    cpuTemperatureWarning: temperature >= THRESHOLDS.cpuTemperature.warning,
    cpuTemperatureCritical: temperature >= THRESHOLDS.cpuTemperature.critical,
    memoryWarning: memory >= THRESHOLDS.memory.warning,
    memoryCritical: memory >= THRESHOLDS.memory.critical,
    gpuTemperatureWarning: gpuTemperature >= THRESHOLDS.gpuTemperature.warning,
    gpuTemperatureCritical: gpuTemperature >= THRESHOLDS.gpuTemperature.critical,
    storageWarning: diskUsage >= THRESHOLDS.storage.warning,
    storageCritical: diskUsage >= THRESHOLDS.storage.critical
  }
  if (health.cpuTemperatureCritical) health.title = "Critical CPU temperature"
  else if (health.gpuTemperatureCritical) health.title = "Critical GPU temperature"
  else if (health.memoryCritical) health.title = "Critical memory usage"
  else if (health.storageCritical) health.title = "Storage critically full"
  else if (health.cpuCritical) health.title = "Critical CPU load"
  else if (health.cpuTemperatureWarning) health.title = "High CPU temperature"
  else if (health.gpuTemperatureWarning) health.title = "High GPU temperature"
  else if (health.memoryWarning) health.title = "High memory usage"
  else if (health.storageWarning) health.title = "Storage almost full"
  else if (health.cpuWarning) health.title = "High CPU load"
  health.level = health.cpuCritical || health.cpuTemperatureCritical || health.memoryCritical
    || health.gpuTemperatureCritical || health.storageCritical ? 2
    : health.cpuWarning || health.cpuTemperatureWarning || health.memoryWarning
      || health.gpuTemperatureWarning || health.storageWarning ? 1 : 0
  return health
}

// The 1-, 5- and 15-minute load averages, or a dash when unreadable.
function formatLoad(load) {
  if (!load || load.length < 3) return "—"
  return load.slice(0, 3).map(function(value) { return Number(value).toFixed(2) }).join(" ")
}

// Swap in use against its size; a machine without swap says so.
function formatSwap(used, total) {
  if (total === null || total === undefined || used === null || used === undefined) return "—"
  if (total <= 0) return "None"
  return formatBytes(used) + " / " + formatBytes(total)
}

// Recent CPU readings as fixed slots for a chart, oldest first: each slot
// holds the latest reading taken in or shortly before it, so the slower
// closed-panel samples still draw a continuous line, and a gap stays empty.
function historySlots(history, now, windowMs, slots, maxGapMs) {
  var result = []
  var slotMs = windowMs / slots
  var gap = maxGapMs || 10000
  var list = history || []
  var index = 0
  var latest = null
  for (var i = 0; i < slots; i++) {
    var slotEnd = now - windowMs + slotMs * (i + 1)
    while (index < list.length && list[index].t <= slotEnd) latest = list[index++]
    result.push(latest && slotEnd - latest.t <= gap ? latest.value : null)
  }
  return result
}

// Appends a reading and drops those older than the window.
function pushHistory(history, t, value, windowMs) {
  var kept = (history || []).filter(function(item) { return t - item.t <= windowMs })
  kept.push({ t: t, value: value })
  return kept
}

// Folds processes with the same name into one row per application: a browser's
// tabs or an app's helpers add up instead of filling the list. The row keeps
// the PID of its largest process, and how many it stands for.
function groupProcesses(rows) {
  var groups = {}
  var order = []
  for (var i = 0; i < (rows || []).length; i++) {
    var row = rows[i]
    var group = groups[row.name]
    if (!group) {
      group = groups[row.name] = Object.assign({}, row, { count: 0, cpu: 0, cpuTopPercent: 0,
        cpuTotalPercent: 0, cpuEquivalent: 0, memoryBytes: 0, memoryPercent: 0, largestBytes: -1 })
      order.push(row.name)
    }
    group.count++
    group.cpu += row.cpu
    group.cpuTopPercent += row.cpuTopPercent
    group.cpuTotalPercent += row.cpuTotalPercent
    group.cpuEquivalent += row.cpuEquivalent
    group.memoryBytes += row.memoryBytes
    group.memoryPercent += row.memoryPercent
    if (row.memoryBytes > group.largestBytes) { group.largestBytes = row.memoryBytes; group.pid = row.pid }
  }
  return order.map(function(name) {
    var group = groups[name]
    delete group.largestBytes
    return group
  })
}

// How many applications the list shows: a whole number from 3 to 10, five by
// default, whatever a hand-edited entry says.
function processCountSetting(value) {
  var count = Math.round(Number(value))
  return isFinite(count) ? clamp(count, 3, 10) : 5
}
