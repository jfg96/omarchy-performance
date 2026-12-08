const assert = require('node:assert/strict')
const fs = require('node:fs')
const vm = require('node:vm')
const path = require('node:path')
const panel = fs.readFileSync(path.join(__dirname, '..', 'Panel.qml'), 'utf8')

// The popup follows Omarchy's own panels: quick actions in the hero, flat
// sections instead of bordered cards, no full-width action at the bottom.
assert.match(panel, /trailingControl:\s*Component\s*\{/, 'the hero carries the quick actions')
assert.equal((panel.match(/^\s*PanelActionButton\s*\{/gm) || []).length, 2, 'refresh and btop are hero icons')
assert.doesNotMatch(panel, /BorderSurface|MetricCard/, 'readings are flat sections, not bordered cards')
assert.doesNotMatch(panel, /"action"/, 'the bottom action row is gone from the cursor order')
assert.match(panel, /Model\.topProcesses\(groupProcesses \? Model\.groupProcesses\(snapshot\.processes\) : snapshot\.processes,/,
  'the list shows one row per application unless the setting turns it off')
assert.match(panel, /DesktopEntries\.heuristicLookup\(process\.name\)/, 'rows use the app name and icon when known')
assert.equal((panel.match(/text: (appEntry && appEntry\.name|process\.count)[^\n]*\n\s*textFormat: Text\.PlainText/g) || []).length, 2,
  'process and app names are plain text')
assert.match(panel, /Commons\.Color\.warning/, 'a warning is drawn in the theme warning colour, not as critical')

const pick = name => panel.match(new RegExp(`^  function ${name}\\([^]*?^  }`, 'm'))[0]
const code = ['moveCursor', 'activateCursor', 'hoverHero', 'levelColor'].map(pick).join('\n')
function view(processes, btop) {
  const calls = []
  const ctx = vm.createContext({
    cursorActive: false, focusSection: 'hero', selectedIndex: 0, sortMode: 'cpu',
    topProcesses: processes, btopAvailable: btop, heroActionCount: btop ? 2 : 1,
    root: { urgent: 'urgent', foreground: 'fg' }, Commons: { Color: { warning: 'warning' } },
    refresh() { calls.push('refresh') }, openBtop() { calls.push('btop') },
    selectSort(mode) { calls.push('sort:' + mode); ctx.sortMode = mode }
  })
  vm.runInContext(code, ctx)
  return { ctx, calls }
}

// Left and right walk the hero; the cursor cannot leave it sideways.
let { ctx, calls } = view([1, 2], true)
ctx.moveCursor(1, 0)
assert.equal(ctx.cursorActive, true)
assert.deepEqual([ctx.focusSection, ctx.selectedIndex], ['hero', 1])
ctx.moveCursor(1, 0)
assert.equal(ctx.selectedIndex, 1, 'btop is the last hero action')
ctx.activateCursor()
ctx.moveCursor(-1, 0)
ctx.moveCursor(-1, 0)
assert.equal(ctx.selectedIndex, 0)
ctx.activateCursor()
assert.deepEqual(calls, ['btop', 'refresh'])

// Down goes hero → sort → processes and stops at the last process; up returns.
ctx.moveCursor(0, 1)
assert.equal(ctx.focusSection, 'sort')
ctx.moveCursor(1, 0)
assert.equal(ctx.sortMode, 'memory', 'left and right on the sort row change the order')
ctx.moveCursor(0, 1)
ctx.moveCursor(0, 1)
ctx.moveCursor(0, 1)
assert.deepEqual([ctx.focusSection, ctx.selectedIndex], ['process', 1])
ctx.activateCursor()
assert.equal(calls.at(-1), 'btop', 'a process row opens the full monitor')
ctx.moveCursor(0, -1)
ctx.moveCursor(0, -1)
assert.equal(ctx.focusSection, 'sort')
ctx.moveCursor(0, -1)
assert.deepEqual([ctx.focusSection, ctx.selectedIndex], ['hero', 0])

// Without btop the hero has one action and processes open nothing.
;({ ctx, calls } = view([], false))
ctx.moveCursor(1, 0)
assert.equal(ctx.selectedIndex, 0, 'no btop icon to move onto')
ctx.moveCursor(0, 1)
ctx.moveCursor(0, 1)
assert.equal(ctx.focusSection, 'sort', 'an empty process list keeps the cursor on the sort row')
ctx.selectedIndex = 1
ctx.focusSection = 'hero'
ctx.activateCursor()
assert.deepEqual(calls, ['refresh'], 'a stale btop index refreshes instead of launching btop')
ctx.focusSection = 'process'
ctx.activateCursor()
assert.deepEqual(calls, ['refresh'])

// Hovering a hero icon puts the keyboard cursor there.
ctx.cursorActive = false
ctx.hoverHero(1)
assert.deepEqual([ctx.cursorActive, ctx.focusSection, ctx.selectedIndex], [true, 'hero', 1])

assert.equal(ctx.levelColor(0), 'fg')
assert.equal(ctx.levelColor(1), 'warning')
assert.equal(ctx.levelColor(2), 'urgent')

console.log('Panel tests passed')
