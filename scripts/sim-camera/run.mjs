#!/usr/bin/env node
// Runs the app's camera tests in its own iOS simulators. See README.md in this folder.
import { execFile, execFileSync, spawn } from 'node:child_process'
import { createHash, randomBytes } from 'node:crypto'
import { appendFileSync, chmodSync, createWriteStream, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import readline from 'node:readline'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'
import { serve } from './gallery.mjs'
import { chooseTests, compareRuns, evidence, findTests, hasHarness, parseApps, parseArgs, parseLine, split, withoutHarness } from './lib.mjs'

const HELP = `Usage: npm run sim:camera -- [options]

  --app [LABEL=]SOURCE  App version to test: a git ref, or a folder that contains ios/. Repeat to compare two
                        versions, for example --app before=2cce760 --app after=e3ab24d.
                        Default: this checkout, with uncommitted changes.
  --tests LIST          Test classes or tests, comma separated, or "all". Default: SmokeTests
  --recipes LIST        Recipe ids for RecipeSurvey. Default: every recipe
  --source replay|live  Picture in front of the camera: a file (default) or the Mac's webcam
  --image PATH|chart    Replay picture. Default: a landscape photo from this repo
  --webcam NAME         Webcam for --source live. Default: the first one
  --scene NAME|EV       daylight (default), overcast, indoor, lamp, candle, or an exposure value
  --scene-after NAME|EV Light for the second half of RecipeSurvey/testLightChangesAfterApplying. Default: indoor
  --profile NAME        pro (default), standard, or 16e (no ultrawide)
  --sims N              Simulators to use at once, 1 to 3. Default: 2. Fewer are used when the Mac already
                        has simulators booted: the total never goes past 3
  --device NAME         Simulator model. Default: iPhone 17 Pro
  --name PREFIX         Simulator name prefix. Default: simcam
  --out FOLDER          Output folder. Default: a new one in the cache folder
  --build FOLDER        Build folder, when testing one app
  --reuse-build         Use the last build in the build folder without building
  --minutes N           Time limit for the tests and the webcam. Default: 20
  --keep-gallery        Keep the gallery page open after the tests, until Ctrl-C
  --no-gallery          Do not start the gallery page
  --delete-sims         Delete the harness simulators that no run is using, then stop`

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
const home = process.env.SIM_CAMERA_HOME || path.join(os.homedir(), 'Library/Caches/protune-sim-camera')
/** Booted simulators on this Mac, counting everyone's. */
const MAX_BOOTED = 3
/** One-minute load above which nothing heavy is started. */
const MAX_LOAD = Number(process.env.SIM_CAMERA_MAX_LOAD || os.cpus().length * 4)
const WAIT_MINUTES = 10
const BUNDLE = 'com.ragnus.mvp'
const run = promisify(execFile)
const sleep = (ms) => new Promise((ok) => setTimeout(ok, ms))
const builds = path.join(home, 'builds.noindex') // Spotlight skips folders with this suffix.
const started = Date.now()
const say = (text) => console.log(`[${String(Math.round((Date.now() - started) / 1000)).padStart(4)}s] ${text}`)
const alive = (pid) => { try { process.kill(pid, 0); return true } catch (e) { return e.code === 'EPERM' } }
const json = (file) => { try { return JSON.parse(readFileSync(file, 'utf8')) } catch { return null } }
const simctl = (...args) => run('xcrun', ['simctl', ...args], { maxBuffer: 1 << 26 })
const git = async (...args) => (await run('git', ['-C', repo, ...args], { maxBuffer: 1 << 28 })).stdout.trim()

// ---- cleanup: only things this process made ----

const children = new Set()
const mine = { sims: new Set(), files: new Set() }
let stopping = false

function start(cmd, args, options = {}) {
  // Own process group, so Ctrl-C reaches this script first and the whole group can be stopped.
  const child = spawn(cmd, args, { detached: true, stdio: ['ignore', 'pipe', 'pipe'], ...options })
  children.add(child)
  child.on('close', () => children.delete(child))
  return child
}

const simFile = (udid) => path.join(home, 'sims', udid)

/** Shuts a harness simulator down and leaves it for the next run, which saves the slow first boot. */
function releaseSimulator(udid) {
  try { execFileSync('xcrun', ['simctl', 'shutdown', udid], { stdio: 'ignore', timeout: 60_000 }) } catch { /* already off */ }
  const sim = json(simFile(udid))
  if (sim) writeFileSync(simFile(udid), JSON.stringify({ ...sim, owner: 0 }))
}

/** xcodebuild can go on testing for a while after SIGTERM alone. */
function killChildren() {
  for (const child of children) try { process.kill(-child.pid, 'SIGTERM') } catch { /* already gone */ }
  if (children.size) try { execFileSync('sleep', ['1']) } catch { /* interrupted */ }
  for (const child of children) try { process.kill(-child.pid, 'SIGKILL') } catch { /* already gone */ }
}

function cleanUp() {
  killChildren()
  stopWebcam()
  for (const udid of mine.sims) releaseSimulator(udid)
  mine.sims.clear()
  for (const file of mine.files) rmSync(file, { force: true, recursive: true })
}
for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
  process.on(signal, () => {
    if (stopping) return
    stopping = true
    say(`${signal}: stopping, shutting down this run's simulators`)
    finishResults('stopped')
    cleanUp()
    process.exit(130)
  })
}

/** Harness simulators: only ones a run created and recorded here. */
const harnessSims = () => readdirSync(path.join(home, 'sims')).map((udid) => ({ udid, ...json(simFile(udid)) }))

/** Shuts down simulators whose run was killed before it could. */
function sweepOrphans() {
  for (const s of harnessSims()) if (s.owner && !alive(s.owner)) { say(`Shutting down ${s.name}, left by run ${s.owner}, which is gone`); releaseSimulator(s.udid) }
}

/** Waits until `ready()` returns true, says once why it waits, and gives up after WAIT_MINUTES. */
async function waitUntil(ready, why) {
  const end = Date.now() + WAIT_MINUTES * 60_000
  for (let told = false; !(await ready());) {
    if (Date.now() > end) throw new Error(`Gave up after ${WAIT_MINUTES} minutes: ${why()}`)
    if (!told) { say(`Waiting up to ${WAIT_MINUTES} minutes: ${why()}`); told = true }
    await sleep(5000)
  }
}

const calm = () => waitUntil(() => os.loadavg()[0] <= MAX_LOAD, () => `the Mac is overloaded (load ${Math.round(os.loadavg()[0])} on ${os.cpus().length} cores, limit ${MAX_LOAD})`)

async function withLock(file, what, body) {
  for (let told = false; ;) {
    try { mkdirSync(file); break } catch (e) {
      if (e.code !== 'EEXIST') throw e
      const owner = Number(json(path.join(file, 'pid')))
      if (owner ? !alive(owner) : Date.now() - statSync(file, { throwIfNoEntry: false })?.mtimeMs > 10_000) { rmSync(file, { recursive: true, force: true }); continue }
      if (!told) { say(`Waiting for another run to finish ${what}`); told = true }
      await sleep(500)
    }
  }
  writeFileSync(path.join(file, 'pid'), String(process.pid))
  mine.files.add(file)
  try { return await body() } finally { rmSync(file, { recursive: true, force: true }); mine.files.delete(file) }
}

// ---- app source and build ----

function swiftFiles(dir) {
  return readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? swiftFiles(path.join(dir, e.name)) : e.name.endsWith('.swift') ? [path.join(dir, e.name)] : []))
}

/**
 * Gives another app version this checkout's harness and nothing else of this checkout: the simulated camera and tests
 * are copied, and the few lines that call them are merged into each file as if they had been written there.
 */
async function addHarness(ios) {
  for (const part of ['SimCameraUITests', 'PhotoRecipes/SimCamera']) {
    mkdirSync(path.join(ios, part), { recursive: true })
    await run('rsync', ['-a', '--delete', `${repo}/ios/${part}/`, `${ios}/${part}/`])
  }
  const mineIOS = path.join(repo, 'ios')
  const hooked = [path.join(mineIOS, 'project.yml'), ...swiftFiles(path.join(mineIOS, 'PhotoRecipes')).filter((f) => !f.includes('/SimCamera/'))].filter((f) => hasHarness(readFileSync(f, 'utf8')))
  for (const file of hooked) {
    const name = path.relative(mineIOS, file), target = path.join(ios, name)
    const theirs = existsSync(target) ? readFileSync(target, 'utf8') : null
    if (theirs === null) throw new Error(`The harness needs ios/${name}, which this app version does not have`)
    // A version that has the harness may have an older one: take its lines out first.
    writeFileSync(target, withoutHarness(theirs))
    const base = path.join(ios, '.harness-base')
    writeFileSync(base, withoutHarness(readFileSync(file, 'utf8')))
    try { await run('git', ['merge-file', '--quiet', target, base, file]) } catch { throw new Error(`The harness lines do not fit into ios/${name} of this app version`) }
    rmSync(base)
  }
}

/** Puts the app's ios/ folder, with this checkout's harness, into the build folder. */
async function prepareSource(app, dir) {
  const src = path.join(dir, 'src')
  const staging = path.join(dir, `staging-${process.pid}`), ios = path.join(staging, 'ios')
  mine.files.add(staging)
  rmSync(staging, { recursive: true, force: true })
  mkdirSync(staging, { recursive: true })
  let from = 'this checkout'
  const folder = app.source && existsSync(path.join(app.source, 'ios')) ? path.resolve(app.source) : null
  if (app.source && !folder) {
    const commit = await git('rev-parse', '--verify', '--quiet', `${app.source}^{commit}`).catch(() => { throw new Error(`${app.source} is neither a git ref nor a folder with ios/`) })
    from = commit.startsWith(app.source) ? commit.slice(0, 8) : `${app.source} (${commit.slice(0, 8)})`
    const tar = path.join(staging, 'ios.tar')
    await run('git', ['-C', repo, 'archive', '--output', tar, commit, 'ios'])
    await run('tar', ['-xf', tar, '-C', staging])
  } else {
    if (folder) from = folder
    await run('rsync', ['-a', '--exclude', '*.xcodeproj', `${folder ?? repo}/ios/`, `${ios}/`])
  }
  if (app.source) await addHarness(ios)
  mkdirSync(src, { recursive: true })
  // Compare contents, so unchanged files keep their dates and the build stays incremental.
  await run('rsync', ['-rlc', '--delete', '--exclude', '*.xcodeproj', `${ios}/`, `${src}/`])
  rmSync(staging, { recursive: true, force: true })
  mine.files.delete(staging)
  return from
}

async function build(app, dir) {
  const products = path.join(dir, 'dd/Build/Products'), packages = path.join(dir, 'packages'), shared = path.join(home, 'packages')
  const built = json(path.join(dir, 'build.json'))
  mkdirSync(dir, { recursive: true })
  return withLock(path.join(dir, 'lock'), `building in ${dir}`, async () => {
    let from = built?.from
    if (options['reuse-build']) {
      if (!built) throw new Error(`No finished build in ${dir}. Run once without --reuse-build.`)
      if (built.source !== (app.source ?? null)) throw new Error(`The build in ${dir} is of ${built.from}, not ${app.source ?? 'this checkout'}`)
      say(`${app.label}: reusing the build of ${from} from ${built.at}`)
    } else {
      rmSync(path.join(dir, 'build.json'), { force: true })
      from = await prepareSource(app, dir)
      await calm()
      say(`${app.label}: building ${from}`)
      if (!existsSync(packages) && existsSync(shared)) await run('cp', ['-Rc', shared, packages])
      const log = path.join(dir, 'build.log')
      await run('xcodegen', ['generate', '--quiet'], { cwd: path.join(dir, 'src') }).catch((e) => { throw new Error(e.code === 'ENOENT' ? 'xcodegen is missing: brew install xcodegen' : e.stderr) })
      const child = start('xcodebuild', ['build-for-testing', '-project', 'PhotoRecipes.xcodeproj', '-scheme', 'SimCamera', '-destination', 'generic/platform=iOS Simulator',
        '-derivedDataPath', path.join(dir, 'dd'), '-clonedSourcePackagesDirPath', packages, '-jobs', String(Math.max(2, Math.floor(os.cpus().length / 2))), `ARCHS=${os.arch() === 'arm64' ? 'arm64' : 'x86_64'}`, 'COMPILER_INDEX_STORE_ENABLE=NO'], { cwd: path.join(dir, 'src') })
      const out = createWriteStream(log)
      child.stdout.pipe(out)
      child.stderr.pipe(out)
      const code = await new Promise((ok) => child.on('close', ok))
      if (code !== 0) {
        const errors = [...new Set(readFileSync(log, 'utf8').split('\n').filter((l) => /^\/.*error:|^xcodebuild: error|^error:/.test(l)))].slice(0, 15)
        throw new Error(`Build of ${from} failed. Log: ${log}\n${errors.join('\n')}`)
      }
      if (!existsSync(shared)) { const temp = `${shared}-${process.pid}`; await run('cp', ['-Rc', packages, temp]); try { renameSync(temp, shared) } catch { rmSync(temp, { recursive: true, force: true }) } }
      writeFileSync(path.join(dir, 'build.json'), JSON.stringify({ source: app.source ?? null, from, at: new Date().toISOString() }))
      say(`${app.label}: built`)
    }
    // Tests use a private copy (instant on APFS), so a later build cannot change a run in progress.
    const copy = path.join(dir, `run-${process.pid}`)
    mine.files.add(copy)
    rmSync(copy, { recursive: true, force: true })
    await run('cp', ['-Rc', products, copy])
    const uiTests = path.join(dir, 'src/SimCameraUITests')
    return {
      from, folder: copy,
      xctestrun: path.join(copy, readdirSync(copy).find((f) => f.endsWith('.xctestrun'))),
      app: path.join(copy, 'Debug-iphonesimulator', readdirSync(path.join(copy, 'Debug-iphonesimulator')).find((f) => f.endsWith('.app') && !f.includes('Runner'))),
      tests: findTests(readdirSync(uiTests).filter((f) => f.endsWith('.swift')).map((f) => readFileSync(path.join(uiTests, f), 'utf8'))),
    }
  })
}

// ---- simulators ----

const booted = async () => Object.values(JSON.parse((await simctl('list', 'devices', 'booted', '-j')).stdout).devices).flat().map((d) => d.udid)

/**
 * Starts up to `count` simulators, one after the other, and never takes the Mac past MAX_BOOTED. Waits for a place
 * for the first one; goes ahead with fewer when there is no room for the rest.
 */
async function bootSimulators(count, prefix, device) {
  while (mine.sims.size < count) {
    const got = await withLock(path.join(home, 'sims.lock'), 'starting a simulator', async () => {
      sweepOrphans()
      const known = new Set(Object.values(JSON.parse((await simctl('list', 'devices', '-j')).stdout).devices).flat().map((d) => d.udid))
      for (const s of harnessSims()) if (!known.has(s.udid)) rmSync(simFile(s.udid), { force: true })
      const free = harnessSims().filter((s) => !s.owner && s.device === device && s.name.startsWith(`${prefix}-`))
      const on = await booted()
      let sim = free.find((s) => on.includes(s.udid))
      if (!sim && on.length >= MAX_BOOTED) return false
      await calm()
      sim ??= free[0]
      if (!sim) {
        const taken = new Set(harnessSims().map((s) => s.name))
        let n = 1
        while (taken.has(`${prefix}-${n}`)) n++
        const name = `${prefix}-${n}`
        sim = { udid: (await simctl('create', name, device)).stdout.trim(), name, device }
      }
      writeFileSync(simFile(sim.udid), JSON.stringify({ owner: process.pid, name: sim.name, device }))
      mine.sims.add(sim.udid)
      if (!on.includes(sim.udid)) await simctl('boot', sim.udid)
      await simctl('bootstatus', sim.udid, '-b')
      say(`${sim.name} is ready`)
      return true
    })
    if (got) continue
    if (mine.sims.size) { say(`Using ${mine.sims.size} simulator${mine.sims.size > 1 ? 's' : ''}: ${MAX_BOOTED} are booted on this Mac`); break }
    await waitUntil(async () => (await booted()).length < MAX_BOOTED, () => `${MAX_BOOTED} simulators are already booted on this Mac`)
  }
  return [...mine.sims]
}

// ---- webcam, shared by every run on this Mac ----

const webcamDir = path.join(home, 'webcam')
const webcamPids = () => { try { return execFileSync('pgrep', ['-f', `^${webcamDir}/webcam-`], { encoding: 'utf8' }).split('\n').filter(Boolean) } catch { return [] } }

/** Live pictures show whoever sits at this Mac. */
async function checkLiveIsSafe(out) {
  const zoom = await run('pgrep', ['-x', 'CptHost']).then(() => true, (e) => e.code !== 1)
  if (zoom) throw new Error('A Zoom meeting is open, so the webcam stays off. Try again after the meeting.')
  const tracked = await run('git', ['-C', out, 'check-ignore', '-q', out]).then(() => false, (e) => e.code === 1)
  if (tracked) throw new Error(`${out} is in a git repository and not ignored. Choose an --out folder outside it for webcam pictures.`)
}

/** Gives up this run's claim and makes sure the webcam is off unless another run needs it. */
function stopWebcam() {
  const lease = path.join(webcamDir, 'leases', String(process.pid))
  if (!existsSync(lease)) return
  rmSync(lease, { force: true })
  if (readdirSync(path.dirname(lease)).some((pid) => alive(Number(pid)))) { say('Webcam: still used by another run'); return }
  // The helper notices within a second; stop it directly if it does not.
  for (let i = 0; i < 16 && webcamPids().length; i++) {
    if (i === 10) for (const pid of webcamPids()) try { process.kill(Number(pid), 'SIGKILL') } catch { /* gone */ }
    try { execFileSync('sleep', ['0.3']) } catch { /* interrupted */ }
  }
  rmSync(path.join(webcamDir, 'frame.jpg'), { force: true })
  say(webcamPids().length ? 'WARNING: the webcam process is still running' : 'Webcam: off, last frame deleted')
}

async function startWebcam(name, minutes) {
  const dir = webcamDir, frame = path.join(dir, 'frame.jpg'), leases = path.join(dir, 'leases')
  mkdirSync(leases, { recursive: true })
  chmodSync(dir, 0o700)
  const source = path.join(repo, 'scripts/sim-camera/webcam.swift')
  const tool = path.join(dir, `webcam-${createHash('sha256').update(readFileSync(source)).digest('hex').slice(0, 12)}`)
  if (!existsSync(tool)) { await run('swiftc', ['-O', source, '-o', `${tool}.${process.pid}`]); renameSync(`${tool}.${process.pid}`, tool) }
  const lease = path.join(leases, String(process.pid))
  writeFileSync(lease, '')
  rmSync(path.join(dir, 'stopped'), { force: true })
  // Not in `children`: another run may still need it when this one ends. It stops itself without leases.
  const child = spawn(tool, [dir, name ?? '', String(minutes)], { detached: true, stdio: ['ignore', 'pipe', 'ignore'] })
  let output = '', ended = null
  child.stdout.on('data', (d) => { output += d })
  child.on('close', (code, signal) => { ended = output.trim() || `the helper stopped without a message (${signal ?? `exit ${code}`})` })
  child.unref()
  const fresh = () => Date.now() - (statSync(frame, { throwIfNoEntry: false })?.mtimeMs ?? 0) < 3000
  for (let i = 0; i < 700 && !fresh(); i++) {
    if (ended && !output.includes('already running')) throw new Error(`Webcam: ${ended}`)
    await sleep(100)
  }
  if (!fresh()) throw new Error(`Webcam gave no picture. ${output.trim()}`)
  say(`Webcam: ${output.trim().split('\n').pop()}`)
  child.stdout.destroy()
  return frame
}

// ---- tests ----

let results = null
const saveResults = () => { writeFileSync(path.join(results.out, 'results.json.part'), JSON.stringify(results, null, 1)); renameSync(path.join(results.out, 'results.json.part'), path.join(results.out, 'results.json')) }

function finishResults(status) {
  if (!results) return
  for (const r of results.runs) for (const t of r.tests) {
    if (t.status === 'running' || t.status === 'waiting') t.status = 'not run'
    Object.assign(t, evidence(path.join(results.out, t.folder)))
  }
  if (results.runs.length === 2) results.compare = compareRuns(...results.runs)
  results.status = status
  results.seconds = Math.round((Date.now() - started) / 1000)
  saveResults()
}

/** Anything the app connects to over the network, apart from this Mac. */
async function watchSockets(udids) {
  while (!stopping) {
    try {
      const pids = (await run('pgrep', ['-f', 'ProTune AI Camera.app/ProTune AI Camera'])).stdout.split('\n').filter(Boolean)
      for (const pid of pids) {
        const command = (await run('ps', ['-o', 'command=', '-p', pid])).stdout
        if (!udids.some((u) => command.includes(u))) continue
        const { stdout } = await run('lsof', ['-nP', '-a', '-p', pid, '-i', '-Fn'])
        for (const n of stdout.split('\n').filter((l) => l.startsWith('n') && l.includes('->') && !/->(127\.0\.0\.1|\[::1\]):/.test(l))) results.network.connections = [...new Set([...results.network.connections, n.slice(1)])]
      }
    } catch { /* no app running, or no sockets */ }
    await sleep(3000)
  }
}

async function runTests({ app, build: b, tests }, udid, env, index) {
  const record = results.runs.find((r) => r.label === app.label)
  const out = path.join(results.out, app.label)
  mkdirSync(out, { recursive: true })
  await simctl('install', udid, b.app)
  for (const service of ['camera', 'microphone', 'photos', 'photos-add']) await simctl('privacy', udid, 'grant', service, BUNDLE)
  if (results.aborted) return
  const log = path.join(out, `xcodebuild-${index}.log`)
  const child = start('xcodebuild', ['test-without-building', '-xctestrun', b.xctestrun, '-destination', `id=${udid}`, '-resultBundlePath', path.join(out, `result-${index}.xcresult`),
    ...tests.map((t) => `-only-testing:SimCameraUITests/${t}`),
    // Collecting diagnostics after a failure can hang for minutes.
    '-collect-test-diagnostics', 'never', '-parallel-testing-enabled', 'NO'],
  { env: { ...process.env, ...Object.fromEntries(Object.entries({ ...env, SIM_OUT: out }).map(([k, v]) => [`TEST_RUNNER_${k}`, v])) } })
  const onLine = (line) => {
    appendFileSync(log, `${line}\n`)
    const e = parseLine(line)
    const t = e && record.tests.find((x) => x.id === e.test)
    if (!t || results.aborted) return
    if (e.type === 'message') t.messages.push(e.text)
    else if (e.type === 'started') t.status = 'running'
    else {
      t.status = e.type
      t.seconds = e.seconds
      say(`${e.type === 'passed' ? 'pass' : e.type.toUpperCase()}  ${results.runs.length > 1 ? `${app.label}: ` : ''}${t.id} (${Math.round(e.seconds)} s)`)
      for (const m of e.type === 'failed' ? t.messages : []) console.log(`        ${m}`)
    }
    saveResults()
  }
  for (const stream of [child.stdout, child.stderr]) readline.createInterface({ input: stream }).on('line', onLine)
  await new Promise((ok) => child.on('close', ok))
}

let options
async function main() {
  options = parseArgs(process.argv.slice(2))
  if (options.help) { console.log(HELP); return 0 }
  if (process.platform !== 'darwin') throw new Error('This needs a Mac with Xcode')
  const apps = parseApps(options.app)
  mkdirSync(path.join(home, 'sims'), { recursive: true })
  chmodSync(home, 0o700)
  sweepOrphans()
  if (options['delete-sims']) {
    for (const s of harnessSims().filter((s) => !s.owner)) { await simctl('delete', s.udid).catch(() => {}); rmSync(simFile(s.udid), { force: true }); say(`Deleted ${s.name}`) }
    return 0
  }

  const out = path.resolve(options.out ?? path.join(home, 'runs', new Date().toISOString().replace(/[:.]/g, '-')))
  if (existsSync(path.join(out, 'results.json'))) throw new Error(`${out} already holds a run. Choose another --out.`)
  mkdirSync(out, { recursive: true })
  if (options.source === 'live') await checkLiveIsSafe(out)
  let image = options.image ?? path.join(repo, 'docs/asc/screenshots/en-US/source/viewfinder-scene.jpg')
  if (image !== 'chart') image = path.resolve(image)
  if (image !== 'chart' && !existsSync(image)) throw new Error(`No picture at ${image}`)

  // Fail on a wrong test name before spending time on a build.
  chooseTests(findTests(readdirSync(path.join(repo, 'ios/SimCameraUITests')).filter((f) => f.endsWith('.swift')).map((f) => readFileSync(path.join(repo, 'ios/SimCameraUITests', f), 'utf8'))), options.tests)

  // The random part tells the tests' requests from other programs that try local ports.
  const token = randomBytes(12).toString('hex')
  const hits = { fromTest: 0, fromApp: 0, fromOthers: [] }
  const canary = http.createServer((req, res) => {
    if (req.url === `/${token}/from-test`) hits.fromTest++
    else if (req.url.includes(token)) hits.fromApp++
    else hits.fromOthers.push(`${req.method} ${req.url.slice(0, 80)} ${req.headers['user-agent'] ?? ''}`.trim())
    res.end('ok')
  })
  await new Promise((ok) => canary.listen(0, '127.0.0.1', ok))

  results = { status: 'building', source: options.source, scene: options.scene ?? 'daylight', profile: options.profile ?? 'pro', out, startedAt: new Date().toISOString(), network: { canary: hits, connections: [] }, runs: apps.map((a) => ({ label: a.label, app: a.source ?? 'this checkout', tests: [] })) }
  saveResults()
  say(`Output: ${out}`)
  // Stops idle sleep in the middle of a run, not sleep from closing the lid. Ends with the run; the screen may turn off.
  spawn('caffeinate', ['-i', '-w', String(process.pid)], { stdio: 'ignore' }).on('error', () => {}).unref()
  const gallery = options['no-gallery'] ? null : await serve(out)
  if (gallery) say(`Gallery: ${gallery.url}`)

  // One heavy thing at a time: builds, then simulators.
  const built = []
  for (const app of apps) {
    const key = createHash('sha256').update(`${repo}\0${app.source ?? ''}`).digest('hex').slice(0, 12)
    built.push(await withLock(path.join(home, 'build.lock'), 'building', () => build(app, path.resolve(options.build ?? path.join(builds, key)))))
  }
  const udids = await bootSimulators(options.sims, options.name ?? 'simcam', options.device ?? 'iPhone 17 Pro')

  const durations = json(path.join(home, 'durations.json')) ?? {}
  const jobs = apps.flatMap((app, i) => {
    const tests = chooseTests(built[i].tests, options.tests)
    results.runs[i].app = built[i].from
    results.runs[i].tests = tests.map((id) => ({ id, status: 'waiting', messages: [], folder: path.join(app.label, 'tests', id.replace('/', '.')) }))
    return split(tests, Math.max(1, Math.round(udids.length / apps.length)), durations).map((group) => ({ app, build: built[i], tests: group }))
  })
  results.status = 'running'
  saveResults()
  say(`Running ${jobs.reduce((n, j) => n + j.tests.length, 0)} tests on ${Math.min(udids.length, jobs.length)} simulators`)
  await calm()
  if (options.source === 'live') { await checkLiveIsSafe(out); image = await startWebcam(options.webcam, options.minutes) }
  watchSockets(udids)
  const env = { SIM_IMAGE: image, SIM_SCENE: results.scene, SIM_SCENE_AFTER: options['scene-after'] ?? 'indoor', SIM_PROFILE: results.profile, SIM_RECIPES: options.recipes ?? '', SIM_CANARY: `http://127.0.0.1:${canary.address().port}/${token}` }
  const abort = (why) => { say(why); results.aborted = why; jobs.length = 0; killChildren() }
  const limit = setTimeout(() => abort(`The time limit of ${options.minutes} minutes passed.`), options.minutes * 60_000)
  const webcam = options.source === 'live' && setInterval(() => {
    if (Date.now() - (statSync(image, { throwIfNoEntry: false })?.mtimeMs ?? 0) < 10_000) return
    clearInterval(webcam)
    let why = 'its helper ended without a message'
    try { why = readFileSync(path.join(webcamDir, 'stopped'), 'utf8') } catch { /* crashed or killed */ }
    abort(`The webcam stopped: ${why}.`)
  }, 2000)
  let index = 0
  await Promise.all(udids.map(async (udid) => { for (let job; (job = jobs.shift());) await runTests(job, udid, env, ++index) }))
  clearTimeout(limit)
  clearInterval(webcam)
  canary.close()
  stopWebcam()
  finishResults(results.aborted ? 'stopped' : 'done')

  const all = results.runs.flatMap((r) => r.tests)
  writeFileSync(path.join(home, 'durations.json'), JSON.stringify({ ...durations, ...Object.fromEntries(all.filter((t) => t.status === 'passed').map((t) => [t.id, t.seconds])) }))
  console.log('')
  for (const r of results.runs) {
    const count = (s) => r.tests.filter((t) => t.status === s).length
    console.log(`${r.label} (${r.app}): ${count('passed')} passed, ${count('failed')} failed${['skipped', 'not run'].filter(count).map((s) => `, ${count(s)} ${s}`).join('')}`)
    for (const t of r.tests.filter((t) => t.status === 'not run')) console.log(`  not run: ${t.id}`)
  }
  const moved = results.compare?.flatMap((c) => c.snaps.filter((s) => Object.keys(s.changes).length).map((s) => `${c.test} ${s.name}`)) ?? []
  if (results.compare) console.log(`State differs in ${moved.length} of ${results.compare.reduce((n, c) => n + c.snaps.length, 0)} pictures`)
  if (results.network.connections.length) console.log(`WARNING: the app connected to ${results.network.connections.join(', ')}`)
  if (hits.fromApp) console.log(`WARNING: ${hits.fromApp} requests from the app reached the test server`)
  if (results.aborted) console.log(`Ended early: ${results.aborted}`)
  console.log(`Results: ${out}/results.json`)
  if (gallery && options['keep-gallery']) {
    cleanUp()
    say(`Gallery stays open at ${gallery.url} until Ctrl-C`)
    await new Promise(() => {})
  }
  const last = results.runs.at(-1).tests
  return !results.aborted && last.length && last.every((t) => ['passed', 'skipped'].includes(t.status)) && !results.network.connections.length && !hits.fromApp ? 0 : 1
}

let code = 1
try { code = await main() } catch (e) { if (!stopping) { console.error(`\n${e.message}`); finishResults('error') } }
if (!stopping) { stopping = true; cleanUp(); process.exit(code) }
