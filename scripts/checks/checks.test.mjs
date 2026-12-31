import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, existsSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { checkBlog } from './blog.mjs'
import { checkLanding, LOCKED_H1 } from './landing.mjs'
import { serverTestsRegistered, noSecretLogging, iosWorkflowsUseXcode27 } from './repo-rules.mjs'
import { affectedTests, xcodebuildArgs } from '../ci/ios-affected-tests.mjs'

function blogWith(slug, md, files = {}) {
  const dir = mkdtempSync(path.join(tmpdir(), 'blog-'))
  mkdirSync(path.join(dir, slug))
  writeFileSync(path.join(dir, slug, 'index.md'), md)
  for (const [f, c] of Object.entries(files)) writeFileSync(path.join(dir, slug, f), c)
  return checkBlog(dir)[0]
}
const good = `---
title: How ProTune sets shutter speed for moving water
description: ProTune reads the scene and picks a slow or fast shutter for waterfalls and rivers. Here is how it decides.
date: 2026-12-01
publish: true
product: protune
keyword: shutter speed
---
Shutter speed decides how water looks.

## Picking a shutter speed

Plain words.
`

test('a clean post passes', () => {
  assert.deepEqual(blogWith('protune-moving-water', good).errors, [])
})

test('blog lint catches the rules finalcut enforces', () => {
  const bad = good
    .replace('product: protune', 'product: finalcap')
    .replace('publish: true\n', '')
    .replace('Plain words.', 'We delve into a seamless flow \u2014 see /api/recommend.\n\n# Big Heading\n\n![](https://x.com/a.png)')
    .replace('## Picking a shutter speed', '## How We Pick The Shutter')
  const errs = blogWith('Bad_Slug', bad).errors.join('\n')
  for (const want of ['lowercase-with-dashes', 'product must be', 'publish: true', 'AI vocabulary', 'em dash', 'API endpoint path', 'no "# " heading', 'needs alt text', 'remote image', 'sentence case heading']) {
    assert.match(errs, new RegExp(want.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')), want)
  }
})

test('description length is enforced', () => {
  const errs = blogWith('p', good.replace(/description: .*/, 'description: too short')).errors
  assert.ok(errs.some((e) => e.includes('description is')))
})

const page = (h1, extra = '', faqVisible = 'Is it free?') => `<html><head><title>ProTune AI Camera landing</title>
<meta name="description" content="${'x'.repeat(60)}"><link rel="canonical" href="https://photo.grepawk.com/" />
<meta property="og:image" content="https://photo.grepawk.com/og.jpg">
<script type="application/ld+json" id="seo-jsonld">[{"@type":"FAQPage","mainEntity":[{"@type":"Question","name":"Is it free?"}]}]</script></head>
<body><section class="landing-hero-glow"><h1>${h1}</h1>${extra}</section><section id="faq">${faqVisible}</section></body></html>`

test('landing passes with the locked H1 and matching FAQ', () => {
  assert.deepEqual(checkLanding(page(LOCKED_H1)), [])
})

test('landing catches H1 change, voice-led hero, GitHub CTA and FAQ drift', () => {
  const errs = checkLanding(page('Speak to your camera', '<a href="https://github.com/x">Source</a>', 'nothing')).join('\n')
  for (const want of ['hero H1 changed', 'voice/speak', 'GitHub', 'not visible in #faq']) assert.match(errs, new RegExp(want.replace(/[/]/g, '\\/')), want)
})

test('built landing passes when dist exists', { skip: !existsSync('dist/index.html') }, () => {
  assert.deepEqual(checkLanding(readFileSync('dist/index.html', 'utf8')), [])
})

test('unregistered server tests are reported', () => {
  const pkg = { scripts: { 'test:server': 'tsx --test server/a.test.ts' } }
  assert.deepEqual(serverTestsRegistered(pkg, ['a.test.ts', 'b.test.ts', 'b.ts']), ['server/b.test.ts is not in the test:server script'])
})

test('secret logging is reported', () => {
  const out = noSecretLogging([['server/x.ts', "console.log('ok')\nconsole.error('key', process.env.XAI_API_KEY)\n"]])
  assert.deepEqual(out, ['server/x.ts:2 logs a secret value'])
})

test('iOS workflows must pin Xcode 27 with no older fallback', () => {
  const files = {
    '.github/workflows/ios-testflight.yml': 'runs-on: macos-15\nfor app in /Applications/Xcode_26.0.app; do\n',
    '.github/workflows/ios-unit-tests.yml': 'runs-on: xcode-27\nbash scripts/select-xcode-27.sh\n',
    '.github/workflows/ios-screenshots.yml': 'runs-on: xcode-27\nbash scripts/select-xcode-27.sh\n',
    'scripts/select-xcode-27.sh': 'echo fallback /Applications/Xcode_16.4.app\n',
    'ios/project.yml': 'IPHONEOS_DEPLOYMENT_TARGET: "18.0"\n',
  }
  const out = iosWorkflowsUseXcode27(Object.keys(files).filter((f) => f.endsWith('.yml')), (f) => files[f]).join('\n')
  for (const want of ['xcode-27', 'macos-*', 'select-xcode-27.sh', 'Xcode 16 or Xcode 26', 'fail when Xcode 27', '17.0']) {
    assert.match(out, new RegExp(want.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')), want)
  }
})

test('current iOS workflows pin Xcode 27', () => {
  assert.deepEqual(iosWorkflowsUseXcode27(), [])
})

test('iOS PRs run only the tests a change can reach', () => {
  const sources = {
    'ios/PhotoRecipes/Engine.swift': 'final class Engine {}',
    'ios/PhotoRecipes/Session.swift': 'final class Session { let e = Engine() }',
    'ios/PhotoRecipes/Session+Video.swift': 'extension Session {}',
    'ios/PhotoRecipes/Push.swift': 'enum Push {} // Engine',
    'ios/PhotoRecipesTests/Support.swift': 'struct Support {}',
    'ios/PhotoRecipesTests/SessionTests.swift': 'final class SessionTests: XCTestCase { let s = Session() }',
    'ios/PhotoRecipesTests/PushTests.swift': 'final class PushTests: XCTestCase { let p = Push.self; let s = Support() }',
  }
  const pick = (...changed) => affectedTests(changed, sources)
  assert.deepEqual(pick('ios/PhotoRecipes/Engine.swift'), ['SessionTests'], 'through Session; a comment is not a use')
  assert.deepEqual(pick('ios/PhotoRecipes/Session+Video.swift'), ['SessionTests'])
  assert.deepEqual(pick('ios/PhotoRecipesTests/Support.swift'), ['PushTests'])
  assert.deepEqual(pick('ios/PhotoRecipesTests/PushTests.swift'), ['PushTests'])
  assert.deepEqual(pick('ios/README.md'), [])
  assert.deepEqual(pick('ios/SimCameraUITests/SmokeTests.swift'), [])
  assert.equal(pick('ios/project.yml'), 'all')
  assert.equal(pick('ios/PhotoRecipes/Deleted.swift'), 'all')
  assert.equal(xcodebuildArgs('all'), '')
  assert.equal(xcodebuildArgs([]), 'none')
  assert.equal(xcodebuildArgs(['A', 'B']), '-only-testing:PhotoRecipesTests/A -only-testing:PhotoRecipesTests/B')
})
