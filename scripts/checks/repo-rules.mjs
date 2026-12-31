// Repo rules that used to be prose in docs/agents/*.md and server/SERVER_CHANGE_CHECKLIST.md.
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
const read = (p) => readFileSync(path.join(root, p), 'utf8')

// Agent-facing text and its byte budget. Grow a budget only with a reason in the PR.
export const AGENT_TEXT_BUDGET = {
  'AGENTS.md': 1500,
  'blog/AGENTS.md': 4000,
  'docs/agents/README.md': 2500,
  'docs/agents/*.md': 2600,
}

/** Every server/*.test.ts must run in `npm run test:server` (CI runs only that list). */
export function serverTestsRegistered(pkg = JSON.parse(read('package.json')), files = readdirSync(path.join(root, 'server'))) {
  const script = pkg.scripts['test:server'] || ''
  return files.filter((f) => f.endsWith('.test.ts') && !script.includes(`server/${f}`)).map((f) => `server/${f} is not in the test:server script`)
}

/** No console.* call may print a secret-looking env var or key variable. */
export function noSecretLogging(sources) {
  const bad = /console\.(?:log|info|warn|error|debug)\([^)]*(?:process\.env\.[A-Z0-9_]*(?:KEY|SECRET|TOKEN|PASSWORD|P8)[A-Z0-9_]*|\b(?:apiKey|secretKey|webhookSecret|p8Contents)\b)/
  const out = []
  for (const [file, src] of sources) src.split('\n').forEach((line, i) => { if (bad.test(line)) out.push(`${file}:${i + 1} logs a secret value`) })
  return out
}

/** Backticked repo paths in agent docs must exist, so docs cannot silently rot. */
export function docPathsExist(files) {
  const out = []
  for (const f of files) {
    const dir = path.dirname(f)
    for (const m of read(f).matchAll(/`((?:\.\.?\/)?(?:src|server|docs|scripts|ios|blog|public|assets|deploy|\.github)\/[\w./-]*[\w/])`/g)) {
      const p = m[1]
      if (/[*<>]/.test(p)) continue
      const abs = /^\.\.?\//.test(p) ? path.join(root, dir, p) : path.join(root, p)
      if (!existsSync(abs)) out.push(`${f}: \`${p}\` does not exist`)
    }
    for (const m of read(f).matchAll(/\]\((\.{1,2}\/[^)#\s]+)/g)) {
      if (!existsSync(path.join(root, dir, m[1]))) out.push(`${f}: link ${m[1]} does not exist`)
    }
  }
  return out
}

/** Prices quoted in agent docs must match the landing page. */
export function pricesMatch(files, landing = read('src/pages/Landing.tsx')) {
  const live = new Set([...landing.matchAll(/\$(\d+\.\d\d)/g)].map((m) => m[1]))
  const out = []
  for (const f of files) for (const m of read(f).matchAll(/\$(\d+\.\d\d)/g)) if (!live.has(m[1])) out.push(`${f}: price $${m[1]} is not on the landing page`)
  return out
}

export function agentTextFiles() {
  const files = ['AGENTS.md', 'blog/AGENTS.md'].filter((f) => existsSync(path.join(root, f)))
  const ad = path.join(root, 'docs/agents')
  if (existsSync(ad)) for (const f of readdirSync(ad)) if (f.endsWith('.md')) files.push(`docs/agents/${f}`)
  return files
}

export function budgets(files) {
  const out = []
  for (const f of files) {
    const limit = AGENT_TEXT_BUDGET[f] ?? (f.startsWith('docs/agents/') ? AGENT_TEXT_BUDGET['docs/agents/*.md'] : undefined)
    const size = statSync(path.join(root, f)).size
    if (limit && size > limit) out.push(`${f} is ${size} bytes (budget ${limit}); replace prose with a check in scripts/checks/`)
  }
  return out
}

const IOS_XCODE_WORKFLOWS = [
  '.github/workflows/ios-testflight.yml',
  '.github/workflows/ios-unit-tests.yml',
  '.github/workflows/ios-screenshots.yml',
]

/** iOS jobs must pin the xcode-27 runner and select-xcode-27.sh; no older-SDK fallback. */
export function iosWorkflowsUseXcode27(files = IOS_XCODE_WORKFLOWS, readFile = read) {
  const out = []
  for (const f of files) {
    const src = readFile(f)
    if (!src.includes('runs-on: xcode-27')) out.push(`${f} must use runs-on: xcode-27`)
    if (/\bruns-on:\s*macos-/.test(src)) out.push(`${f} must not run iOS builds on a macos-* image`)
    if (!src.includes('scripts/select-xcode-27.sh')) out.push(`${f} must call scripts/select-xcode-27.sh`)
    if (/Xcode_1[0-9]|Xcode_26/.test(src)) out.push(`${f} must not select Xcode 16 or Xcode 26`)
  }
  const selector = readFile('scripts/select-xcode-27.sh')
  if (!selector.includes('exit 1')) out.push('scripts/select-xcode-27.sh must fail when Xcode 27 / iOS 27 SDK is missing')
  if (/Xcode_1[0-9]|Xcode_26/.test(selector)) out.push('scripts/select-xcode-27.sh must not fall back to Xcode 16 or 26')
  const deployment = readFile('ios/project.yml')
  if (!/IPHONEOS_DEPLOYMENT_TARGET:\s*"17\.0"/.test(deployment)) {
    out.push('ios/project.yml must keep IPHONEOS_DEPLOYMENT_TARGET 17.0')
  }
  return out
}

const SIM_ONLY = '#if DEBUG && targetEnvironment(simulator)'

/** The simulated camera must not reach a phone: every mention sits inside `SIM_ONLY`, and CI's scheme leaves its tests out. */
export function simCameraStaysInSimulator(sources, projectYml = read('ios/project.yml')) {
  const out = []
  for (const [file, src] of sources) {
    const stack = []
    src.split('\n').forEach((line, i) => {
      const t = line.trim()
      if (t.startsWith('#if')) stack.push(t === SIM_ONLY)
      else if (t.startsWith('#else')) stack[stack.length - 1] = false
      else if (t.startsWith('#endif')) stack.pop()
      else if (!stack.includes(true) && (file.includes('/SimCamera/') ? t !== '' : /\bSim(?:Camera|Capture|Network|Sensor|State|Photo|Device)\w*\b|SIM_/.test(t))) {
        out.push(`${file}:${i + 1} uses the simulated camera outside ${SIM_ONLY}`)
      }
    })
  }
  const scheme = projectYml.match(/^schemes:\n[\s\S]*?^ {2}PhotoRecipes:\n((?: {4}.*\n)+)/m)?.[1]
  if (!scheme) out.push('ios/project.yml has no PhotoRecipes scheme')
  else if (scheme.includes('SimCamera')) out.push('ios/project.yml: the PhotoRecipes scheme must not include SimCameraUITests')
  return out
}

function walk(dir, exts, acc = []) {
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    if (e.name === 'node_modules' || e.name.startsWith('.')) continue
    const p = path.join(dir, e.name)
    if (e.isDirectory()) walk(p, exts, acc)
    else if (exts.some((x) => e.name.endsWith(x))) acc.push(p)
  }
  return acc
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const docs = agentTextFiles()
  const code = walk(path.join(root, 'server'), ['.ts']).filter((f) => !f.endsWith('.test.ts')).map((f) => [path.relative(root, f), readFileSync(f, 'utf8')])
  // AGENT_TEXT_EVAL=1 skips the doc-text rules so ablation conditions with different docs run identical checks.
  const docRules = process.env.AGENT_TEXT_EVAL === '1' ? [] : [...docPathsExist(docs), ...pricesMatch(docs), ...budgets(docs)]
  const swift = walk(path.join(root, 'ios/PhotoRecipes'), ['.swift']).map((f) => [path.relative(root, f), readFileSync(f, 'utf8')])
  const errors = [...serverTestsRegistered(), ...noSecretLogging(code), ...iosWorkflowsUseXcode27(), ...simCameraStaysInSimulator(swift), ...docRules]
  for (const e of errors) console.error(`ERROR rules: ${e}`)
  if (errors.length) process.exit(1)
  console.log(`repo rules: ok (${docs.length} agent text files)`)
}
