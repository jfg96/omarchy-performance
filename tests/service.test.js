const assert = require('node:assert/strict')
const fs = require('node:fs')
const vm = require('node:vm')
const path = require('node:path')
const read = name => fs.readFileSync(path.join(__dirname, '..', name), 'utf8')
const manifest = JSON.parse(read('manifest.json'))
const panel = read('Panel.qml')
const service = read('Service.qml')

// The bar builds one widget per monitor; the shell loads a service once.
assert.deepEqual(manifest.kinds, ['service', 'bar-widget'])
assert.equal(manifest.entryPoints.service, 'Service.qml')
assert.equal(manifest.entryPoints.barWidget, 'Panel.qml')
// Settings Omarchy's bar editor shows, with defaults the panel also uses.
const schema = Object.fromEntries(manifest.barWidget.schema.map(entry => [entry.key, entry]))
assert.deepEqual(Object.keys(schema).sort(), ['groupProcesses', 'processCount', 'processSort'])
for (const [key, value] of Object.entries(manifest.barWidget.defaults))
  assert.equal(schema[key].defaultValue, value, `${key} has one default`)
assert.deepEqual(schema.processSort.options, ['cpu', 'memory'])
assert.match(panel, /setting\("processCount", 5\)/)
assert.match(panel, /setting\("groupProcesses", true\)/)

// Collectors, timers and the IPC target exist once, in the service.
assert.doesNotMatch(panel, /^\s*(Process|IpcHandler|StdioCollector)\s*\{/m,
  'a per-monitor widget must not run collectors')
// The rotating hero phrase is the popup's own animation, not a sample timer.
assert.deepEqual([...panel.matchAll(/^\s*Timer\s*\{\s*id:\s*(\w+)/gm)].map(m => m[1]),
  ['performancePhraseTimer'])
assert.equal((panel.match(/^\s*Timer\s*\{/gm) || []).length, 1, 'a per-monitor widget must not run sample timers')
assert.match(panel, /^\s*manageIpc:\s*false\s*$/m,
  'the widget must not register oma.performance once per monitor')
assert.doesNotMatch(panel, /^\s*ipcTarget:/m)
assert.equal((service.match(/^\s*Process\s*\{/gm) || []).length, 4)
assert.match(service, /IpcHandler\s*\{\s*target:\s*"oma\.performance"/)
assert.match(panel, /bar\.shell\.serviceFor\(manifestPluginId\)/)

// IPC calls are routed back through the shell to the focused monitor's widget.
const summonView = service.match(/^  function summonView\([^]*?^  }/m)[0]
const calls = []
const ctx = vm.createContext({ manifestPluginId: 'oma.performance', shell: {
  summon(id, payload) { calls.push(['summon', id, payload]); return true },
  hide(id) { calls.push(['hide', id]); return false }
} })
vm.runInContext(summonView, ctx)
assert.equal(ctx.summonView('summon'), 'ok')
assert.equal(ctx.summonView('hide'), 'unknown', 'a refused hide is reported')
assert.equal(ctx.summonView('toggle'), 'unknown', 'a missing shell action is reported')
assert.deepEqual(calls, [['summon', 'oma.performance', '{}'], ['hide', 'oma.performance']])
ctx.shell = null
assert.equal(ctx.summonView('summon'), 'unknown')
for (const name of ['open', 'show', 'close', 'hide', 'toggle'])
  assert.match(service, new RegExp(`function ${name}\\(\\): string \\{ return root\\.summonView\\(`),
    `IPC ${name} must stay available`)

// Each widget reports its own popup to the shared view count exactly once.
const viewCode = [
  service.match(/^  function viewOpened\([^]*?^  }/m)[0],
  service.match(/^  function viewClosed\([^]*?^  }/m)[0]
].join('\n')
const engine = vm.createContext({ openViewCount: 0, gpuActivityWarming: false, previousGpuActivityRaw: {},
  refreshes: 0, gpuWarmupTimer: { stop() {} } })
engine.refresh = () => { engine.refreshes++ }
vm.runInContext(viewCode, engine)
const syncOpenState = panel.match(/^  function syncOpenState\([^]*?^  }/m)[0]
const destruction = panel.match(/^  Component\.onDestruction: (.*)$/m)[1]
function view() {
  const v = vm.createContext({ engine, opened: false, viewRegistered: false })
  vm.runInContext(syncOpenState + '\nfunction destroyed() { ' + destruction + ' }', v)
  return v
}
const left = view()
const right = view()
left.opened = true; left.syncOpenState()
left.syncOpenState()
assert.equal(engine.openViewCount, 1, 'a repeated sync does not count the same popup twice')
right.opened = true; right.syncOpenState()
assert.equal(engine.openViewCount, 2)
assert.equal(engine.refreshes, 2, 'opening a popup asks for fresh samples')
left.opened = false; left.syncOpenState()
assert.equal(engine.openViewCount, 1, 'closing one monitor keeps the other popup sampling')
right.destroyed()
assert.equal(engine.openViewCount, 0, 'a widget destroyed while open releases its view')
left.destroyed()
assert.equal(engine.openViewCount, 0, 'a closed widget releases nothing')
const orphan = vm.createContext({ engine: null, opened: true, viewRegistered: false })
vm.runInContext(syncOpenState, orphan)
orphan.syncOpenState()
assert.equal(orphan.viewRegistered, false, 'a widget without a service stays unregistered')

// A closed panel samples /proc itself; the collector runs while a popup is
// open, before the first full sample and once the last one is a minute old.
const refreshSystem = service.match(/^  function refreshSystem\([^]*?^  }/m)[0]
let clock = 100000
const sampler = vm.createContext({ Date: { now: () => clock }, systemCollector: { running: false },
  systemRefreshPending: false, anyViewOpen: false, lightCache: null, lastFullSampleAt: 0,
  fullSampleIntervalMs: 60000, light: 0 })
sampler.sampleLight = () => { sampler.light++ }
vm.runInContext(refreshSystem, sampler)
sampler.refreshSystem()
assert.equal(sampler.systemCollector.running, true, 'the first sample is a full one')
sampler.systemCollector.running = false
sampler.lightCache = {}
sampler.lastFullSampleAt = clock
clock += 8000
sampler.refreshSystem()
assert.deepEqual([sampler.systemCollector.running, sampler.light], [false, 1], 'closed ticks start no process')
clock += 52000
sampler.refreshSystem()
assert.equal(sampler.systemCollector.running, true, 'a minute later the collector runs again')
sampler.systemCollector.running = false
sampler.lastFullSampleAt = clock
sampler.anyViewOpen = true
sampler.refreshSystem()
assert.equal(sampler.systemCollector.running, true, 'an open popup always gets full samples')
assert.equal(sampler.light, 1)

console.log('Service tests passed')
