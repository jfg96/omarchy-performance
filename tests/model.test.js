const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const vm = require("node:vm")

// QML's .pragma library is not JavaScript syntax in Node. Evaluate the same
// source after removing only that directive, without adding test-only exports.
const source = fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8")
const model = vm.runInNewContext(source.replace(/^\.pragma library\s*\n/, "") +
  "\n({ buildSnapshot, lightSample, processCountSetting, groupProcesses, historySlots, pushHistory, formatLoad, formatSwap, buildGpuSnapshot, sampleState, topProcesses, gpuNote, gpuPairs, gpuName, gpuTooltip, keepGpuNames, orderGpus, status })")

function sample(total, idle, uptime, processes = [], diskRead = 0) {
  return [
    `SYSTEM\t${total}\t${idle}\t1000\t500\t${uptime}\t45000\t4\t4096`,
    `DISK\t/\t10000\t2000\t8000\t${diskRead}\t0`,
    ...processes.map(p => `PROC\t${p.pid}\t${p.name}\t${p.ticks}\t${p.start}\t${p.rss}`)
  ].join("\n")
}

const first = model.buildSnapshot(sample(1000, 700, 10, [
  { pid: 12, name: "worker", ticks: 20, start: "100", rss: 10 }
], 100), null)
assert.ok(first)
assert.equal(first.cpu, 0, "the first reading has no CPU delta")
assert.equal(first.memoryPercent, 50)
assert.equal(first.temperature, 45)
assert.equal(first.cpuCount, 4, "the logical CPU count reaches the panel")

const second = model.buildSnapshot(sample(1100, 750, 12, [
  { pid: 12, name: "worker", ticks: 30, start: "100", rss: 20 },
  { pid: 13, name: "new", ticks: 5, start: "105", rss: 5 }
], 120), first.raw)
assert.equal(second.cpu, 50)
assert.equal(second.disk.readRate, 5120)
assert.equal(second.processes[0].cpuTotalPercent, 10)
assert.equal(second.processes[0].cpuEquivalent, 0.4)
assert.equal(second.processes[1].cpuEquivalent, 0, "a new process has no previous delta")
assert.equal(model.topProcesses(second.processes, "memory", 1)[0].pid, 12)
assert.equal(model.topProcesses(second.processes, "cpu", 1)[0].pid, 12,
  "CPU ranking still uses the current process delta")

const vanished = model.buildSnapshot(sample(1150, 775, 13, [
  { pid: 13, name: "new", ticks: 9, start: "105", rss: 5 }
]), second.raw)
assert.deepEqual(Array.from(model.topProcesses(vanished.processes, "memory", 5).map(p => p.pid)), [13],
  "a process absent from the next sample must disappear from memory ranking")
const memoryTies = model.buildSnapshot(sample(1200, 800, 14, [
  { pid: 30, name: "larger", ticks: 0, start: "300", rss: 30 },
  { pid: 22, name: "tie", ticks: 0, start: "220", rss: 20 },
  { pid: 21, name: "tie", ticks: 0, start: "210", rss: 20 }
]), vanished.raw)
assert.deepEqual(Array.from(model.topProcesses(memoryTies.processes, "memory", 5).map(p => p.pid)),
  [30, 21, 22], "memory ranking uses RSS descending and PID to break ties")

const reusedPid = model.buildSnapshot(sample(1200, 800, 14, [
  { pid: 12, name: "replacement", ticks: 80, start: "200", rss: 5 }
], 90), second.raw)
assert.equal(reusedPid.processes[0].cpuEquivalent, 0, "PID reuse must not inherit CPU time")
assert.equal(reusedPid.disk.readRate, 0, "reset disk counters must not produce a negative rate")

const reset = model.buildSnapshot(sample(100, 70, 1), second.raw)
assert.equal(reset.cpu, 0, "reset CPU counters must not create a negative percentage")
assert.equal(model.buildSnapshot("", second.raw), null)
assert.equal(model.buildSnapshot("SYSTEM\t1\t0\t0\t0\t0\t0\t4\t4096", second.raw), null)

assert.equal(model.sampleState(0, 1000, 1500, false), "loading")
assert.equal(model.sampleState(0, 1000, 1500, true), "error")
assert.equal(model.sampleState(1000, 5999, 1500, false), "current")
assert.equal(model.sampleState(1000, 6001, 1500, false), "stale")
assert.equal(model.sampleState(1000, 9000, 8000, false), "current")
assert.equal(model.sampleState(1000, 2000, 1500, true), "stale")

const gpuBase = sample(1000, 700, 10) +
  "\nGPU2\t0000:00:02.0\tIntel\tIntegrated GPU\t-\t-\t-\t-" +
  "\nGPU2\t0000:03:00.0\tAMD\tDiscrete GPU\t72\t1073741824\t4294967296\t91" +
  "\nGPUCLIENT\t0000:00:02.0\t7\trender\t1000000000\t1"
const gpuNext = sample(1100, 750, 12) +
  "\nGPU2\t0000:00:02.0\tIntel\tIntegrated GPU\t-\t-\t-\t-" +
  "\nGPU2\t0000:03:00.0\tAMD\tDiscrete GPU\t72\t1073741824\t4294967296\t91" +
  "\nGPUCLIENT\t0000:00:02.0\t7\trender\t2000000000\t1" +
  "\nGPUCLIENT\t0000:00:02.0\t8\trender\t9999999999\t1"
const gpuFirst = model.buildSnapshot(gpuBase, null)
assert.equal(gpuFirst.gpus.length, 2)
assert.equal(gpuFirst.gpus[1].usage, null, "client activity needs a prior sample")
const gpuSecond = model.buildSnapshot(gpuNext, gpuFirst.raw)
const standaloneGpuFirst = model.buildGpuSnapshot("GPU_SCAN\n" + gpuBase.split("\n").filter(line => line.startsWith("GPU")).join("\n"), null, 0)
const standaloneGpuSecond = model.buildGpuSnapshot("GPU_SCAN\n" + gpuNext.split("\n").filter(line => line.startsWith("GPU")).join("\n"),
  standaloneGpuFirst.raw, 2)
assert.equal(standaloneGpuSecond.gpus[1].usage, 50, "GPU deltas work without a system sample")
assert.equal(model.buildGpuSnapshot("", standaloneGpuSecond.raw, 2), null,
  "failed GPU collection cannot invalidate a system sample")
assert.equal(gpuSecond.gpus[0].vendor, "AMD", "discrete GPUs precede integrated GPUs")
assert.equal(gpuSecond.gpus[1].usage, 50)
assert.equal(gpuSecond.gpus[1].usageSource, "clients")
assert.equal(gpuSecond.gpus[0].usage, 72)
assert.equal(gpuSecond.gpus[0].usageSource, "device")
assert.equal(model.gpuNote(gpuSecond.gpus[1]), "Visible app activity")
assert.match(model.gpuTooltip(gpuSecond.gpus[1]), /not total GPU utilization/)
assert.equal(model.gpuNote(gpuSecond.gpus[0]), "", "device utilization needs no note")
const devicePairs = model.gpuPairs(gpuSecond.gpus[0])
assert.deepEqual(Array.from(devicePairs, pair => pair.label), ["VRAM", "Temperature"])
assert.equal(devicePairs[0].value, "1.0 GiB / 4.0 GiB")
assert.equal(devicePairs[1].level, 2, "a critical GPU temperature is marked on its own value")
assert.equal(model.status(0, 0, -1, gpuSecond.gpus, null).gpuTemperatureCritical, true)

const gpuReset = model.buildSnapshot(sample(1200, 800, 14) +
  "\nGPU2\t0000:00:02.0\tIntel\tIntegrated GPU\t-\t-\t-\t-" +
  "\nGPUCLIENT\t0000:00:02.0\t7\trender\t1\t1", gpuSecond.raw)
assert.equal(gpuReset.gpus[0].usage, null, "reset client counters must not create activity")
assert.equal(gpuReset.raw.gpuClients[0].busyNs, 2000000000,
  "a temporary regression keeps the last high-water mark")
const gpuRecovered = model.buildSnapshot(sample(1300, 850, 16) +
  "\nGPU2\t0000:00:02.0\tIntel\tIntegrated GPU\t-\t-\t-\t-" +
  "\nGPUCLIENT\t0000:00:02.0\t7\trender\t2200000000\t1", gpuReset.raw)
assert.equal(gpuRecovered.gpus[0].usage, 10)

const gpuJump = model.buildSnapshot(sample(1400, 900, 18) +
  "\nGPU2\t0000:00:02.0\tIntel\tIntegrated GPU\t-\t-\t-\t-" +
  "\nGPUCLIENT\t0000:00:02.0\t7\trender\t99999999999\t1", gpuRecovered.raw)
assert.equal(gpuJump.gpus[0].usage, null, "implausible jumps must not show as 100% activity")

const multiBase = sample(1000, 700, 10) +
  "\nGPU2\t0000:00:02.0\tIntel\tIntel Corporation Raptor Lake-S UHD Graphics\t-\t-\t-\t-" +
  "\nGPUCLIENT\t0000:00:02.0\t1\trender\t1000000000\t1" +
  "\nGPUCLIENT\t0000:00:02.0\t2\trender\t1000000000\t1" +
  "\nGPUCLIENT\t0000:00:02.0\t1\tvideo\t1000000000\t2"
const multiNext = sample(1100, 750, 12) +
  "\nGPU2\t0000:00:02.0\tIntel\tIntel Corporation Raptor Lake-S UHD Graphics\t-\t-\t-\t-" +
  "\nGPUCLIENT\t0000:00:02.0\t1\trender\t1500000000\t1" +
  "\nGPUCLIENT\t0000:00:02.0\t1\trender\t1500000000\t1" +
  "\nGPUCLIENT\t0000:00:02.0\t2\trender\t1500000000\t1" +
  "\nGPUCLIENT\t0000:00:02.0\t1\tvideo\t3000000000\t2" +
  "\nGPUCLIENT\t0000:00:02.0\t3\trender\t9000000000\t1"
const multiFirst = model.buildSnapshot(multiBase, null)
const multiSecond = model.buildSnapshot(multiNext, multiFirst.raw)
assert.equal(multiSecond.raw.gpuClients.length, 4, "duplicate client records are counted once")
assert.equal(multiSecond.gpus[0].usage, 50,
  "two render clients add to 50%, and a two-engine video group also reaches 50%")
assert.equal(model.gpuName(multiSecond.gpus[0]), "Intel UHD Graphics")
assert.equal(model.gpuName({vendor:"NVIDIA",name:"NVIDIA GeForce RTX 5070 Laptop GPU"}), "GeForce RTX 5070")
assert.equal(model.gpuName({vendor:"AMD",name:"Advanced Micro Devices, Inc. [AMD/ATI] Radeon RX 7900"}), "Radeon RX 7900")
assert.equal(model.gpuName({vendor:"Other",name:"Unfamiliar Device"}), "Unfamiliar Device")
assert.equal(model.gpuName({vendor:"NVIDIA",name:"NVIDIA Corporation GB206M [GeForce RTX 5070 Max-Q / Mobile]"}),
  "GeForce RTX 5070", "a PCI ID name reads like the nvidia-smi name")
const sleepingCard = model.buildGpuSnapshot(
  "GPU_SCAN\nGPU2\tn\tNVIDIA\tNVIDIA Corporation GB206M\t-\t-\t-\t-\tsuspended\n", null, 0).gpus[0]
assert.equal(sleepingCard.usage, 0)
assert.equal(model.gpuNote(sleepingCard), "Sleeping to save power")
assert.deepEqual(Array.from(model.gpuPairs(sleepingCard)), [], "a sleeping GPU shows no readings")
assert.match(model.gpuTooltip(sleepingCard), /not woken up/)
const remembered = model.keepGpuNames([sleepingCard, { id: "i", name: "UHD", asleep: false }],
  [{ id: "n", name: "NVIDIA GeForce RTX 5070 Laptop GPU" }, { id: "i", name: "Old" }])
assert.equal(remembered[0].name, "NVIDIA GeForce RTX 5070 Laptop GPU", "a sleeping card keeps its awake name")
assert.equal(remembered[1].name, "UHD", "awake cards always use the fresh name")
assert.deepEqual(Array.from(model.orderGpus([
  {id:"0000:00:02.0",vendor:"Intel",memoryTotalBytes:null},
  {id:"0000:05:00.0",vendor:"Other",memoryTotalBytes:null},
  {id:"0000:04:00.0",vendor:"AMD",memoryTotalBytes:4096},
  {id:"0000:01:00.0",vendor:"NVIDIA",memoryTotalBytes:8192}
]).map(gpu => gpu.id)), ["0000:01:00.0", "0000:04:00.0", "0000:00:02.0", "0000:05:00.0"])
const bareGpu = {usage:null,usageSource:"unavailable",memoryUsedBytes:null,memoryTotalBytes:null,temperature:null}
assert.equal(model.gpuNote(bareGpu), "Visible activity unavailable")
assert.deepEqual(Array.from(model.gpuPairs(bareGpu)), [], "missing optional metrics are left out, not shown as zero")
assert.equal(model.gpuPairs({usage:10,usageSource:"device",memoryUsedBytes:null,memoryTotalBytes:null,temperature:83})[0].level, 1)

const removed = model.buildSnapshot(sample(1200, 800, 14) +
  "\nGPU2\t0000:00:02.0\tIntel\tIntel GPU\t-\t-\t-\t-" +
  "\nGPUCLIENT\t0000:00:02.0\t4\trender\t5000000000\t1", multiSecond.raw)
assert.equal(removed.gpus[0].usage, null, "disappeared and new clients provide no comparable delta")

// A closed panel reads /proc itself between full samples.
const stat = "cpu  100 5 50 800 20 3 2 1 0 0\ncpu0 50 2 25 400 10 1 1 0 0 0\ncpu1 50 3 25 400 10 2 1 1 0 0\nintr 1"
const meminfo = "MemTotal:       1000 kB\nMemFree:         100 kB\nMemAvailable:    600 kB\nCached:          300 kB\nSwapTotal:       400 kB\nSwapFree:        100 kB\n"
const cache = { pageSize: 4096, disk: { mount: "/", total: 10000, used: 2000, available: 8000, readSectors: 70, writeSectors: 80 } }
const light = model.lightSample(stat, meminfo, "500.25 900.00\n", "51000\n",
  "1 2 300 4 5 6 400 8 9 10 11", cache, "0.52 0.60 0.71 2/900 1234\n")
assert.equal(light, "SYSTEM\t981\t820\t1000\t600\t500.25\t51000\t2\t4096\nMEMX\t300\t400\t100" +
  "\nLOAD\t0.52\t0.60\t0.71\nDISK\t/\t10000\t2000\t8000\t300\t400")
const lightSnapshot = model.buildSnapshot(light, null)
assert.ok(lightSnapshot, "a light sample is a valid system sample")
assert.equal(lightSnapshot.cachedBytes, 300 * 1024)
assert.equal(lightSnapshot.swapUsedBytes, 300 * 1024)
assert.equal(lightSnapshot.swapTotalBytes, 400 * 1024)
assert.equal(model.formatLoad(lightSnapshot.load), "0.52 0.60 0.71")
assert.equal(model.formatLoad(null), "—")
assert.equal(model.formatSwap(0, 0), "None", "a machine without swap says so")
assert.equal(model.formatSwap(null, null), "—", "unread swap is unavailable, not none")
assert.equal(model.formatSwap(512 * 1024 * 1024, 2 * 1024 * 1024 * 1024), "512 MiB / 2.0 GiB")
const legacy = model.buildSnapshot(sample(1000, 700, 10), null)
assert.equal(legacy.cachedBytes, null, "a sample without MEMX leaves cache unavailable")
assert.equal(legacy.load, null)
assert.match(model.lightSample(stat, meminfo, "1", "", "", cache), /\nDISK\t\/\t10000\t2000\t8000\t70\t80$/,
  "unreadable disk counters keep the full sample's instead of dropping to zero")
assert.equal(model.lightSample(stat, meminfo, "1", "999999", "", null).split("\t")[6], "0",
  "an implausible temperature is unavailable, and no disk record is invented without capacity")
assert.equal(model.lightSample("", meminfo, "1", "", "", cache), "", "no CPU line is no sample")

// Process CPU after light samples is measured against the last full one.
const fullA = model.buildSnapshot(sample(1000, 700, 10, [{ pid: 7, name: "busy", ticks: 100, start: "1", rss: 1 }]), null)
const between = model.buildSnapshot(sample(1100, 750, 12), fullA.raw)
assert.equal(between.hasProcesses, false)
assert.equal(between.processes.length, 0)
const fullB = model.buildSnapshot(sample(1200, 800, 14, [{ pid: 7, name: "busy", ticks: 150, start: "1", rss: 1 }]), between.raw)
assert.equal(fullB.hasProcesses, true)
assert.equal(fullB.processes[0].cpuTotalPercent, 25, "50 of 200 ticks since the last full sample")

// CPU history: fixed slots, oldest first, carrying slower samples forward
// but leaving a real gap empty.
let history = []
for (const [t, value] of [[1000, 10], [41000, 50], [49000, 70], [50000, 90]])
  history = model.pushHistory(history, t, value, 70000)
assert.deepEqual(Array.from(model.historySlots(history, 61000, 60000, 6)),
  [10, null, null, 50, 90, null], "each slot shows its latest reading; more than ten silent seconds leave a gap")
history = model.pushHistory(history, 90000, 5, 70000)
assert.equal(history[0].t, 41000, "readings older than the window are dropped")
assert.deepEqual(Array.from(model.historySlots([], 1000, 60000, 3)), [null, null, null])

// Processes with the same name fold into one application row.
const row = (pid, name, cpu, mem) => ({ pid, name, cpu, cpuTopPercent: cpu, cpuTotalPercent: cpu / 4,
  cpuEquivalent: cpu / 100, memoryBytes: mem, memoryPercent: mem / 100 })
const grouped = model.groupProcesses([row(10, "Web", 20, 100), row(11, "shell", 5, 50), row(12, "Web", 30, 300)])
assert.equal(grouped.length, 2)
assert.deepEqual([grouped[0].name, grouped[0].count, grouped[0].cpuTopPercent, grouped[0].memoryBytes, grouped[0].pid],
  ["Web", 2, 50, 400, 12], "a group adds up its processes and keeps its largest PID")
assert.equal(grouped[1].count, 1)
assert.equal(model.topProcesses(grouped, "cpu", 1)[0].name, "Web", "groups are ranked by their total")
assert.equal(grouped[0].largestBytes, undefined)

assert.deepEqual([5, "7", 1, 99, "x", null, 4.6].map(model.processCountSetting), [5, 7, 3, 10, 5, 3, 5],
  "the list length is a whole number from 3 to 10")

console.log("Model tests passed")
