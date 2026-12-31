import { test } from 'node:test'
import assert from 'node:assert/strict'
import http from 'node:http'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { simCameraStaysInSimulator } from './repo-rules.mjs'
import { chooseTests, compareRuns, findTests, hasHarness, parseApps, parseArgs, parseLine, split, stateChanges, summary, withoutHarness } from '../sim-camera/lib.mjs'
import { serve } from '../sim-camera/gallery.mjs'

const yml = 'schemes:\n  PhotoRecipes:\n    test:\n      targets:\n        - PhotoRecipesTests\n  SimCamera:\n    test:\n'

test('simulated camera code outside its #if is reported', () => {
  const guard = '#if DEBUG && targetEnvironment(simulator)'
  const ok = `let a = 1\n${guard}\nlet s = SimCamera.makeSession()\n#else\nlet s = AVCaptureSession()\n#endif\n`
  assert.deepEqual(simCameraStaysInSimulator([['ios/PhotoRecipes/A.swift', ok]], yml), [])
  for (const bad of ['SimCamera.shared', `${guard}\n#endif\nSimCamera.shared`, `${guard}\n#else\nSimCamera.shared\n#endif`, '#if DEBUG\nSimCamera.shared\n#endif']) {
    assert.equal(simCameraStaysInSimulator([['ios/PhotoRecipes/A.swift', bad]], yml).length, 1, bad)
  }
  assert.equal(simCameraStaysInSimulator([['ios/PhotoRecipes/SimCamera/B.swift', 'import UIKit']], yml).length, 1)
  assert.equal(simCameraStaysInSimulator([], yml.replace('- PhotoRecipesTests', '- SimCameraUITests')).length, 1)
})

test('options are checked', () => {
  assert.equal(parseArgs([]).sims, 2)
  assert.deepEqual(parseArgs(['--app', 'before=origin/main', '--app=after=fix/x']).app, ['before=origin/main', 'after=fix/x'])
  for (const bad of [['--sims', '4'], ['--source', 'phone'], ['--nope'], ['--out'], ['--out', '--sims']]) assert.throws(() => parseArgs(bad), undefined, bad.join(' '))
  assert.deepEqual(parseApps(['before=origin/main', 'fix/x']), [{ label: 'before', source: 'origin/main' }, { label: 'fix-x', source: 'fix/x' }])
  assert.throws(() => parseApps(['main', 'main']))
})

test('tests are found, chosen and shared out', () => {
  const all = findTests(['final class A: SimCameraTestCase {\n    func testOne() throws {\n    func helper() {}\n    func testTwo() {', 'class B: SimCameraTestCase {\n    func testThree() {'])
  assert.deepEqual(all, ['A/testOne', 'A/testTwo', 'B/testThree'])
  assert.deepEqual(chooseTests(all, 'A/testTwo,B'), ['A/testTwo', 'B/testThree'])
  assert.throws(() => chooseTests(all, 'C'))
  assert.deepEqual(split(all, 2, { 'A/testOne': 30, 'A/testTwo': 10, 'B/testThree': 10 }), [['A/testOne'], ['A/testTwo', 'B/testThree']])
  assert.deepEqual(split(['x'], 3), [['x']])
})

test('the harness can be taken out of an app file and merged into another version of it', () => {
  const guard = '    #if DEBUG && targetEnvironment(simulator)\n'
  const plain = 'struct A {\n    let a = 1\n\n    let session = AVCaptureSession()\n    let z = 1\n\n    func f() {}\n}\n'
  const hooked = `struct A {\n    let a = 1\n\n${guard}    init() { SimCamera.start() }\n    #endif\n\n${guard}    let session = SimCamera.makeSession()\n    #else\n    let session = AVCaptureSession()\n    #endif\n    let z = 1\n\n    func f() {}\n}\n`
  assert.equal(withoutHarness(hooked), plain)
  const other = `${guard}    let debug = true\n    #endif\n`
  assert.equal(withoutHarness(other), other, 'blocks that are not the harness stay')

  const dir = mkdtempSync(path.join(tmpdir(), 'merge-')), file = (n, text) => { writeFileSync(path.join(dir, n), text); return path.join(dir, n) }
  const target = file('theirs', plain.replace('func f() {}', 'func f() { changed() }'))
  execFileSync('git', ['merge-file', target, file('base', plain), file('mine', hooked)])
  assert.equal(readFileSync(target, 'utf8'), hooked.replace('func f() {}', 'func f() { changed() }'))

  for (const f of ['ios/project.yml', 'ios/PhotoRecipes/PhotoRecipesApp.swift', 'ios/PhotoRecipes/Services/CameraSession.swift', 'ios/PhotoRecipes/Features/Camera/CameraPreviewView.swift', 'ios/PhotoRecipes/Features/Library/LibraryView.swift']) {
    const src = readFileSync(f, 'utf8')
    assert.ok(hasHarness(src), `${f} should call the harness`)
    assert.ok(!hasHarness(withoutHarness(src)), `${f} keeps harness lines after withoutHarness`)
  }
})

test('xcodebuild output becomes results', () => {
  assert.deepEqual(parseLine("Test Case '-[SimCameraUITests.A testOne]' failed (4.250 seconds)."), { type: 'failed', test: 'A/testOne', seconds: 4.25 })
  assert.deepEqual(parseLine('/x/A.swift:7: error: -[SimCameraUITests.A testOne] : nope'), { type: 'message', test: 'A/testOne', text: 'A.swift:7 nope' })
  assert.equal(parseLine('Testing started'), null)
})

test('two runs are compared by picture', () => {
  const state = (iso, look) => summary({ app: { look, optimizeRuns: 1 }, device: { iso }, finder: { shown: [0.5, 0.5, 0.5], raw: [0, 0, 0] }, frames: 9 })
  assert.deepEqual(stateChanges(state(100, null), state(100.5, null)), {}, 'within 1%')
  assert.deepEqual(stateChanges(state(100, 'a'), state(400, null)), { 'app.look': ['a', null], 'device.iso': [100, 400] })
  const run = (iso, status) => ({ tests: [{ id: 'A/testOne', status, snaps: [{ name: 'x', image: '01-x.png', state: state(iso, null) }] }] })
  const [c] = compareRuns(run(100, 'failed'), run(400, 'passed'))
  assert.deepEqual([c.before, c.after, c.snaps[0].changes], ['failed', 'passed', { 'device.iso': [100, 400] }])
})

test('the gallery serves only pictures of its folder, and only to this Mac', async () => {
  const outer = mkdtempSync(path.join(tmpdir(), 'gallery-')), root = path.join(outer, 'out')
  mkdirSync(path.join(root, 'app/tests/A.testOne'), { recursive: true })
  writeFileSync(path.join(root, 'app/tests/A.testOne/01-x.png'), 'png')
  writeFileSync(path.join(outer, 'secret.png'), 'no')
  writeFileSync(path.join(root, 'results.json'), JSON.stringify({ status: 'done', source: 'replay', runs: [{ label: 'app', app: 'x', tests: [{ id: 'A/testOne', status: 'passed', messages: [], folder: 'app/tests/A.testOne' }] }] }))
  const { server, url } = await serve(root)
  try {
    const data = await (await fetch(`${url}/data`)).json()
    const image = data[0].runs[0].tests[0].snaps[0].image
    assert.equal(await (await fetch(url + image)).text(), 'png')
    for (const p of ['/f/results.json', '/f/..%2Fsecret.png', '/f/%2e%2e/secret.png']) assert.equal((await fetch(url + p)).status, 404, p)
    const { port } = server.address()
    const status = await new Promise((ok) => http.get({ host: '127.0.0.1', port, path: '/data', headers: { Host: 'evil.example' } }, (r) => { r.resume(); ok(r.statusCode) }))
    assert.equal(status, 403)
  } finally { server.close(); server.closeAllConnections() }
})
