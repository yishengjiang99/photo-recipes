// Pure helpers for the simulator camera runner and gallery. Tested in scripts/checks/sim-camera.test.mjs.
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import path from 'node:path'

const FLAGS = {
  out: 'one', app: 'many', tests: 'one', recipes: 'one', sims: 'one', source: 'one', image: 'one', webcam: 'one', scene: 'one', 'scene-after': 'one',
  profile: 'one', device: 'one', name: 'one', build: 'one', minutes: 'one',
  'reuse-build': 'flag', 'keep-gallery': 'flag', 'no-gallery': 'flag', 'delete-sims': 'flag', help: 'flag',
}

export function parseArgs(argv) {
  const o = { app: [] }
  for (let i = 0; i < argv.length; i++) {
    const [key, inline] = argv[i].replace(/^--/, '').split(/=(.*)/s)
    const kind = argv[i].startsWith('--') && FLAGS[key]
    if (!kind) throw new Error(`Unknown option ${argv[i]}. Run with --help.`)
    if (kind === 'flag') { o[key] = true; continue }
    const value = inline ?? argv[++i]
    if (!value || value.startsWith('--')) throw new Error(`--${key} needs a value`)
    if (kind === 'many') o[key].push(value); else o[key] = value
  }
  o.sims = Number(o.sims ?? 2)
  if (![1, 2, 3].includes(o.sims)) throw new Error('--sims must be 1, 2 or 3')
  o.minutes = Number(o.minutes ?? 20)
  if (!(o.minutes > 0 && o.minutes <= 120)) throw new Error('--minutes must be between 1 and 120')
  o.source ??= 'replay'
  if (!['replay', 'live'].includes(o.source)) throw new Error('--source must be replay or live')
  if (o['reuse-build'] && o.app.length > 1 && o.build) throw new Error('--build is for one app; leave it out to reuse the default folders of several')
  return o
}

const slug = (s) => s.replace(/[^\w.-]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 60) || 'app'

/** `label=source` or `source`; no source means this checkout. */
export function parseApps(list) {
  if (!list.length) return [{ label: 'app', source: null }]
  const apps = list.map((a) => {
    const m = a.match(/^([\w.-]+)=(.+)$/s)
    return m ? { label: slug(m[1]), source: m[2] } : { label: slug(a), source: a }
  })
  if (new Set(apps.map((a) => a.label)).size !== apps.length) throw new Error('Each --app needs its own label, for example --app before=origin/main')
  return apps
}

/** Test ids ("SmokeTests/testX") declared in Swift sources. */
export function findTests(sources) {
  return sources.flatMap((src) => {
    const out = []
    let cls = null
    for (const line of src.split('\n')) {
      const c = line.match(/^(?:final\s+)?class\s+(\w+)\s*:\s*\w+/)
      if (c) cls = c[1]
      const t = line.match(/^\s+func\s+(test\w+)\s*\(\s*\)/)
      if (cls && t) out.push(`${cls}/${t[1]}`)
    }
    return out
  })
}

export function chooseTests(all, wanted = 'SmokeTests') {
  if (wanted === 'all') return all
  return [...new Set(wanted.split(',').map((w) => w.trim()).filter(Boolean).flatMap((w) => {
    const hits = all.filter((t) => t === w || t.startsWith(`${w}/`))
    if (!hits.length) throw new Error(`No test called ${w}. Tests: ${all.join(', ')}`)
    return hits
  }))]
}

/** Longest tests first, each to the emptiest group. */
export function split(tests, groups, seconds = {}) {
  const out = Array.from({ length: groups }, () => ({ tests: [], load: 0 }))
  const cost = (t) => seconds[t] ?? 12
  for (const t of [...tests].sort((a, b) => cost(b) - cost(a))) {
    const g = out.reduce((a, b) => (b.load < a.load ? b : a))
    g.tests.push(t)
    g.load += cost(t)
  }
  return out.map((g) => g.tests).filter((g) => g.length)
}

/** One line of xcodebuild output → a test event, or null. */
export function parseLine(line) {
  let m = line.match(/^Test Case '-\[\w+\.(\w+) (\w+)\]' (started|passed|failed|skipped)(?: \(([\d.]+) seconds\))?/)
  if (m) return { type: m[3], test: `${m[1]}/${m[2]}`, seconds: m[4] ? Number(m[4]) : undefined }
  m = line.match(/^(?:.*\/)?([^/]+\.swift):(\d+): error: -\[\w+\.(\w+) (\w+)\] : (.*)$/)
  return m ? { type: 'message', test: `${m[3]}/${m[4]}`, text: `${m[1]}:${m[2]} ${m[5]}` } : null
}

const HOOK = /^[ \t]*#if DEBUG && targetEnvironment\(simulator\)\n([\s\S]*?)^[ \t]*#endif\n(\n?)/gm

/** An app file or project.yml as it would be if this harness did not exist. */
export function withoutHarness(src) {
  if (/^targets:/m.test(src)) return src.replace(/^ {2}# Simulator camera tests[\s\S]*?(?=^schemes:)/m, '').replace(/^ {2}SimCamera:\n(?: {4}.*\n?)+/m, '')
  return src.replace(HOOK, (all, body, blank, at) => {
    if (!body.includes('SimCamera')) return all
    const other = body.split(/^[ \t]*#else\n/m)[1] ?? ''
    // A block between two blank lines takes one of them with it.
    return other + (!other && src.slice(0, at).endsWith('\n\n') ? '' : blank)
  }).replace(/^.*\.accessibilityIdentifier\("library\..*\n/gm, '')
}
export const hasHarness = (src) => /SimCamera|\.accessibilityIdentifier\("library\./.test(src)

const readJSON = (p) => { try { return JSON.parse(readFileSync(p, 'utf8')) } catch { return null } }

/** Files a test left behind: snaps (screenshot plus state) and stills. */
export function evidence(dir) {
  const files = existsSync(dir) ? readdirSync(dir).sort() : []
  return {
    snaps: files.filter((f) => /^\d+-.*\.png$/.test(f)).map((f) => ({
      name: f.replace(/^\d+-|\.png$/g, ''), image: f, state: summary(readJSON(path.join(dir, f.replace(/\.png$/, '.json')))),
    })),
    stills: files.filter((f) => /^still-\d+\.jpg$/.test(f)),
  }
}

/** The part of a state file worth comparing: what the app believes, what the camera was told, average colour. */
export function summary(state) {
  if (!state) return null
  const out = {}
  const walk = (v, key) => {
    if (v && typeof v === 'object' && !Array.isArray(v)) for (const k of Object.keys(v)) walk(v[k], key ? `${key}.${k}` : k)
    else out[key] = v
  }
  const { app, device, scene, finder, profile } = state
  walk({ app: { ...app, optimizeRuns: undefined }, device, scene, finder: { shown: finder?.shown }, profile }, '')
  for (const k of Object.keys(out)) if (out[k] === undefined) delete out[k]
  return out
}

const same = (a, b) => {
  if (typeof a === 'number' && typeof b === 'number') return Math.abs(a - b) <= Math.max(Math.abs(a), Math.abs(b)) * 0.01 + 1e-9
  if (Array.isArray(a) && Array.isArray(b) && typeof a[0] === 'number') return a.length === b.length && a.every((v, i) => Math.abs(v - b[i]) <= 0.01)
  return JSON.stringify(a ?? null) === JSON.stringify(b ?? null)
}

/** State values that differ: { key: [before, after] }. Numbers within 1% count as equal. */
export function stateChanges(a, b) {
  if (!a || !b) return {}
  const keys = [...new Set([...Object.keys(a), ...Object.keys(b)])]
  return Object.fromEntries(keys.filter((k) => !same(a[k], b[k])).map((k) => [k, [a[k] ?? null, b[k] ?? null]]))
}

/** Pairs two runs by test and snap name. */
export function compareRuns(before, after) {
  return [...new Set([...before.tests, ...after.tests].map((t) => t.id))].map((id) => {
    const [a, b] = [before, after].map((r) => r.tests.find((t) => t.id === id))
    const names = [...new Set([...(a?.snaps ?? []), ...(b?.snaps ?? [])].map((s) => s.name))]
    return {
      test: id, before: a?.status ?? 'missing', after: b?.status ?? 'missing',
      snaps: names.map((name) => {
        const [x, y] = [a, b].map((t) => t?.snaps.find((s) => s.name === name))
        return { name, before: x?.image ?? null, after: y?.image ?? null, changes: stateChanges(x?.state, y?.state) }
      }),
    }
  })
}
