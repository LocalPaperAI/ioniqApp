const assert = require('node:assert/strict')
const test = require('node:test')
const fs = require('node:fs')
const vm = require('node:vm')
function load(name) {
    const context = {}
    const code = fs.readFileSync(__dirname + '/../ui/' + name + '.js', 'utf8')
    vm.runInNewContext(code.replace('.pragma library', ''), context)
    return context
}
const layout = load('HomeLayout')
const provider = load('HomeControl')
const tile = itemID => ({itemID, visible: true, label: String(itemID)})
const stock = n => Array.from({length: n}, (_, i) => tile(i))
const apps = [101, 102, 103].map(tile)
const ids = rows => Array.from(rows, r => r.itemID)
const grid = (rows, saved = [], extra = apps) =>
    layout.arrange(rows.map(layout.snapshot), extra.map(layout.snapshot), saved, 12, 3)

test('24 tiles fit, tile 25 opens the third page', () => {
    const first = grid(stock(21))
    assert.equal(first.length, 24)
    const next = grid(stock(22), ids(first))
    assert.equal(next.length, 36)
    assert.equal(next[24].itemID, 21)
    assert.equal(grid(stock(33))[35].itemID, 103)
    assert.throws(() => grid(stock(34)), /full/)
})
test('cross-page moves and deliberate gaps survive rebuilding', () => {
    const moved = ids(grid(stock(24)))
    ;[moved[4], moved[26]] = [moved[26], moved[4]]
    ;[moved[24], moved[33]] = [moved[33], moved[24]]
    const result = grid(stock(24), moved)
    assert.deepEqual(ids(result), moved)
    assert.equal(result[4].itemID, 103)
    assert.equal(result[33].itemID, 101)
})
test('removal folds page three into available slots without moving a pinned tile', () => {
    const moved = ids(grid(stock(24)))
    ;[moved[4], moved[26]] = [moved[26], moved[4]]
    const smaller = ids(grid(stock(15), moved))
    assert.equal(smaller.length, 24)
    assert.equal(smaller[4], 103)
    assert.deepEqual(smaller.filter(id => id >= 0).sort(), ids(stock(15).concat(apps)).sort())
})
test('hidden rows stay reserved and duplicate IDs are rejected', () => {
    const hidden = Object.freeze({itemID: 103, visible: false})
    assert.throws(() => grid([hidden]), /in use/)
    assert.throws(() => grid(stock(1), [], [tile(9), tile(9)]), /in use/)
    assert.throws(() => grid([tile(1), tile(1)]), /Duplicate/)
    assert.equal(ids(grid([hidden], [], [])).includes(hidden.itemID), false)
})
test('a removed app leaves other positions intact', () => {
    const saved = ids(grid(stock(15)))
    const result = ids(grid(stock(15), saved, apps.slice(1)))
    assert.deepEqual(result.slice(15,18), [-1,102,103])
})

test('a malformed order cannot duplicate rows or add unknown tiles', () => {
    const result = ids(grid(stock(3), [1, 1, 999999, 101, 102, 103]))
    assert.deepEqual(result.filter(id => id >= 0).sort(), ids(stock(3).concat(apps)).sort())
})

test('fast drops coalesce and the editor sees the latest order immediately', () => {
    const requests = []
    layout.XMLHttpRequest = class {
        open(method, path) { this.method = method; this.path = path }
        send(body) { this.body = body; requests.push(this) }
        complete() { this.readyState = 4; this.onreadystatechange() }
    }
    layout.XMLHttpRequest.DONE = 4
    const path = 'file:///test-layout.json'
    layout.saveOrder(path, [1,2,3])
    layout.saveOrder(path, [3,2,1])
    layout.saveOrder(path, [2,3,1])
    assert.equal(requests.length, 1)
    assert.deepEqual(layout.readOrder(path), [2,3,1])
    requests[0].complete()
    assert.equal(requests.length, 2)
    assert.equal(requests[1].body, '[2,3,1]')
    requests[1].complete()
})

test('eight-slot grids grow at 17 and keep cross-page drops', () => {
    const small = (n, saved) => layout.arrange(stock(n), apps.map(layout.snapshot), saved || [], 8, 3)
    assert.equal(small(13).length, 16)
    const saved = ids(small(14))
    assert.equal(saved.length, 24)
    ;[saved[0], saved[16]] = [saved[16], saved[0]]
    assert.deepEqual(ids(small(14, saved)), saved)
    assert.throws(() => small(22), /full/)
})

test('Kia brand and add-on positions carry over to the editor after renumbering', () => {
    const addon = name => ({name, icon:'icon.png', page:'file:///addons/' + name + '/app.qml'})
    const home = {ioniqHomeBrand:'kia_blue', ioniqAddons:[addon('music')]}
    const rows = provider.rows(home, [])
    assert.equal(rows[0].label, 'Kia Control')
    assert.ok(rows[1].localIcon.endsWith('/icon_ioniq_terminal_kia_day.png'))
    assert.ok(layout.snapshot(rows[1]).nightIcon.endsWith('_kia_night.png'))
    assert.equal(rows[2].itemID, 99010)
    const saved = [layout.key(rows[2]), 99001, 99002]
    home.ioniqAddons.unshift(addon('clock'))
    provider.rows(home, [])
    const editor = layout.arrange([], provider.rows(null, []), saved, 12, 3)
    assert.equal(editor[0].itemID, 99011)
    assert.equal(editor[0].label, 'music')
    assert.equal(editor[1].label, 'Kia Control')
    assert.equal(editor[3].label, 'clock')
    const neon = provider.rows({ioniqHomeBrand:'kia'}, [])
    assert.equal(neon[0].label, 'Kia Control')
    assert.ok(neon[0].localIcon.endsWith('/icon_ioniq_control_kia.png'))
    assert.equal(layout.snapshot(neon[0]).nightIcon, '')
})

test('New 2.0 and Kia use the same icon files as the stock app loaders', () => {
    const rows = provider.rows({ioniqHomeModel:'elantra'}, ['-gui:1'])
    assert.equal(rows[0].label, 'Hyundai Control')
    assert.ok(rows[0].localIcon.endsWith('/icon_ioniq_control_new2_elantra.png'))
    assert.ok(rows[1].localIcon.endsWith('/icon_ioniq_terminal_new2.png'))
    const kia = provider.rows({ioniqHomeBrand:'kia'}, ['-gui:1'])
    assert.equal(kia[0].label, 'Kia Control')
    assert.ok(kia[0].localIcon.endsWith('_kia.png'))
    assert.equal(provider.rows({}, [])[0].label, 'IONIQ Control')
})

test('Genesis Home and editor use the same Control name and metal icons', () => {
    for (const home of [{}, null]) {
        const rows = provider.rows(home, ['-gui:2'])
        assert.equal(rows[0].label, 'Genesis Control')
        assert.equal(rows[1].label, 'Terminal')
        for (const row of rows) assert.ok(row.localIcon.endsWith('_genesis.png'))
    }
})

test('Control tile label localizes per language and carries over to editor', () => {
    const da = provider.rows({ioniqHomeBrand: 'hyundai', ioniqHomeLang: 'da'}, [])
    assert.equal(da[0].label, 'IONIQ Kontrol')
    assert.equal(da[1].label, 'Terminal')

    const daKia = provider.rows({ioniqHomeBrand: 'kia', ioniqHomeLang: 'da'}, [])
    assert.equal(daKia[0].label, 'Kia Kontrol')

    const it = provider.rows({ioniqHomeBrand: 'hyundai', ioniqHomeLang: 'it'}, [])
    assert.equal(it[0].label, 'Controllo IONIQ')

    const zh = provider.rows({ioniqHomeBrand: 'hyundai', ioniqHomeLang: 'zh'}, [])
    assert.equal(zh[0].label, 'IONIQ 控制')
    provider.rows({ioniqHomeBrand: 'hyundai', ioniqHomeLang: 'it'}, [])

    // Rearrange editor calls rows(null, args) and must retain the last active language
    const ed = provider.rows(null, [])
    assert.equal(ed[0].label, 'Controllo IONIQ')
    assert.equal(ed[1].label, 'Terminal')

    const en = provider.rows({ioniqHomeBrand: 'hyundai'}, [])
    assert.equal(en[0].label, 'IONIQ Control')
})
