// Picks the iOS test classes a pull request can affect. Prints one line for $GITHUB_OUTPUT:
//   args=                                      run the full suite
//   args=-only-testing:PhotoRecipesTests/A …   run these classes
//   args=none                                  nothing to run (build only)
// Usage: node scripts/ci/ios-affected-tests.mjs <base-ref>
//
// A test is affected when it reaches a changed file within MAX_HOPS type references.
// This can miss longer chains, so pushes to main always run the full suite.
import { execFileSync } from 'node:child_process'
import { readFileSync, readdirSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const APP = 'ios/PhotoRecipes/'
const TESTS = 'ios/PhotoRecipesTests/'
const MAX_HOPS = 2
// The simulator camera tests have their own scheme, which CI does not build.
const IGNORED = /\.(md|png|jpe?g)$|\.xcodeproj\/project\.pbxproj$|^ios\/SimCameraUITests\//

const withoutComments = (s) => s.replace(/\/\/[^\n]*/g, '')
const matches = (s, re) => [...s.matchAll(re)].map((m) => m[1])

/**
 * @param {string[]} changed repo-relative paths
 * @param {Record<string, string>} sources Swift sources by repo-relative path
 * @returns {'all' | string[]} test class names
 */
export function affectedTests(changed, sources) {
  const files = changed.filter((f) => !IGNORED.test(f))
  // Project settings, resources, fixtures, CI and deleted files can affect anything.
  if (files.some((f) => !(f in sources))) return 'all'

  const text = Object.fromEntries(Object.entries(sources).map(([f, s]) => [f, withoutComments(s)]))
  const owners = new Map()
  const add = (map, key, value) => map.set(key, (map.get(key) ?? new Set()).add(value))
  for (const [f, s] of Object.entries(text)) {
    // An extension file counts as part of the type it extends.
    for (const name of matches(s, /\b(?:class|struct|enum|actor|protocol|typealias|extension)\s+([A-Z]\w*)/g)) add(owners, name, f)
  }
  const uses = {}
  for (const [f, s] of Object.entries(text)) {
    uses[f] = new Set(matches(s, /\b([A-Z]\w*)/g).flatMap((name) => [...(owners.get(name) ?? [])]))
  }
  const reaches = (start) => {
    const seen = new Set([start])
    let edge = [start]
    for (let hop = 0; hop < MAX_HOPS; hop++) {
      edge = edge.flatMap((f) => [...uses[f]]).filter((f) => !seen.has(f) && seen.add(f))
    }
    return seen
  }
  const out = []
  for (const f of Object.keys(sources).filter((p) => p.startsWith(TESTS))) {
    const classes = matches(text[f], /\bclass\s+(\w+)\s*:\s*XCTestCase\b/g)
    if (!classes.length) continue
    const seen = reaches(f)
    if (files.some((c) => seen.has(c))) out.push(...classes)
  }
  return out.sort()
}

export function xcodebuildArgs(result) {
  if (result === 'all') return ''
  if (!result.length) return 'none'
  return result.map((c) => `-only-testing:PhotoRecipesTests/${c}`).join(' ')
}

function swiftSources(root) {
  const out = {}
  for (const dir of [APP, TESTS]) {
    for (const f of readdirSync(path.join(root, dir), { recursive: true })) {
      if (String(f).endsWith('.swift')) out[dir + f] = readFileSync(path.join(root, dir, String(f)), 'utf8')
    }
  }
  return out
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
  const diff = execFileSync('git', ['diff', '--name-only', '--no-renames', process.argv[2], 'HEAD'], { cwd: root, encoding: 'utf8' })
  const changed = diff.split('\n').filter(Boolean)
  // Web and server files in the same PR do not matter here.
  const relevant = changed.filter((f) => f.startsWith('ios/') || /ios-unit-tests\.yml$|select-xcode-27\.sh$|ios-affected-tests\.mjs$/.test(f))
  const result = affectedTests(relevant, swiftSources(root))
  console.error(result === 'all' ? 'Full suite' : `${result.length} affected test classes: ${result.join(', ') || 'none'}`)
  console.log(`args=${xcodebuildArgs(result)}`)
}
