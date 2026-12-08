const assert = require("node:assert/strict")
const { execFileSync } = require("node:child_process")
const path = require("node:path")
const fs = require("node:fs")
const os = require("node:os")
const vm = require("node:vm")

const script = path.join(__dirname, "..", "collect.sh")
const source = fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8")
const model = vm.runInNewContext(source.replace(/^\.pragma library\s*\n/, "") +
  "\n({ buildSnapshot, lightSample })")

const output = execFileSync(script, [], { encoding: "utf8", timeout: 15000 })
assert.ok(output.startsWith("SYSTEM\t"), "system collector must emit a system record")
assert.ok(output.includes("\nDISK\t"), "system collector must emit a disk record")
const snapshot = model.buildSnapshot(output, null)
assert.ok(snapshot, "system output must be accepted by Model.js")
assert.ok(snapshot.memoryTotalBytes > 0)
assert.equal(snapshot.gpus.length, 0, "system collection must not wait for GPU telemetry")
assert.equal(snapshot.gpuScanned, false)

// The full sample names the files a closed panel reads without a subprocess,
// and a light sample built from them agrees with the collector.
const paths = output.split("\n").find(line => line.startsWith("PATHS\t"))
assert.ok(paths, "system collector must name the files behind its readings")
assert.equal(snapshot.raw.full, true)
const [, temperaturePath, blockStatPath] = paths.split("\t")
const readOr = file => { try { return file ? fs.readFileSync(file, "utf8") : "" } catch (e) { return "" } }
const light = model.lightSample(readOr("/proc/stat"), readOr("/proc/meminfo"), readOr("/proc/uptime"),
  readOr(temperaturePath), readOr(blockStatPath),
  { pageSize: snapshot.raw.system.pageSize, disk: snapshot.raw.disk }, readOr("/proc/loadavg"))
const lightSnapshot = model.buildSnapshot(light, snapshot.raw)
assert.ok(lightSnapshot, "a light sample from the named files is valid")
assert.equal(lightSnapshot.raw.full, false)
assert.equal(lightSnapshot.memoryTotalBytes, snapshot.memoryTotalBytes)
assert.equal(lightSnapshot.raw.system.cpuCount, snapshot.raw.system.cpuCount)
assert.equal(lightSnapshot.temperature >= 0, snapshot.temperature >= 0, "the light sample reads the same sensor")
if (snapshot.disk) assert.equal(lightSnapshot.disk.total, snapshot.disk.total)
assert.equal(lightSnapshot.swapTotalBytes, snapshot.swapTotalBytes, "both producers read the same swap size")
assert.ok(snapshot.cachedBytes !== null && lightSnapshot.cachedBytes !== null)
assert.equal(Array.isArray(snapshot.load) || snapshot.load === null, true)
assert.equal(lightSnapshot.load === null, snapshot.load === null, "both producers read the load average")

const fixture = fs.mkdtempSync(path.join(os.tmpdir(), "performance-system-only-"))
try {
  const marker = path.join(fixture, "gpu-invoked")
  const smi = path.join(fixture, "nvidia-smi")
  fs.writeFileSync(smi, `#!/bin/sh\ntouch '${marker}'\nexit 1\n`)
  fs.chmodSync(smi, 0o755)
  const isolated = execFileSync(script, [], {
    encoding: "utf8", timeout: 15000,
    env: { ...process.env, PERFORMANCE_NVIDIA_SMI: smi }
  })
  assert.ok(model.buildSnapshot(isolated, snapshot.raw), "GPU failure must not invalidate system sampling")
  assert.equal(fs.existsSync(marker), false, "system collection must not invoke GPU commands")
} finally {
  fs.rmSync(fixture, { recursive: true, force: true })
}

console.log("Collector tests passed")
