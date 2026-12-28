import { test } from 'node:test'
import assert from 'node:assert/strict'

const { sanitizeProps, tagTestTelemetry } = await import('./telemetry.ts')

test('sanitizeProps keeps the full auto_optimize_success prop set', () => {
  // AOTelemetrySerializer.readyProps alone sends 23 keys; merged with the
  // caller's base props the success event carries 34+. The old 24-key cap
  // silently dropped an arbitrary tail of these (dictionary order is not
  // stable), losing planner/verify/GPU props. 40 keys must survive intact.
  const raw: Record<string, unknown> = {}
  for (let i = 0; i < 40; i++) raw[`k${i}`] = i
  const out = sanitizeProps(raw)
  assert.ok(out)
  assert.equal(Object.keys(out).length, 40)
  assert.equal(out.k39, 39)
})

test('sanitizeProps still drops blocked PII keys without counting them', () => {
  const out = sanitizeProps({ email: 'a@b.c', phone: '555', keep: 'yes', n: 3 })
  assert.deepEqual(out, { keep: 'yes', n: 3 })
})

test('sanitizeProps still drops payload-like strings and truncates long ones', () => {
  const out = sanitizeProps({
    img: `data:image/png;base64,${'A'.repeat(50)}`,
    huge: 'x'.repeat(4001),
    long: 'word '.repeat(60),
    ok: true,
  })
  assert.ok(out)
  assert.equal('img' in out, false)
  assert.equal('huge' in out, false)
  assert.equal(String(out.long).length, 200)
  assert.equal(out.ok, true)
})

test('sanitizeProps keeps a full 45-dim feature_vector intact', () => {
  const vector = Array.from({ length: 45 }, (_, i) => (i % 2 === 0 ? '0.00' : '-1.00')).join(',')
  assert.ok(vector.length > 200)
  assert.ok(vector.length <= 512)
  const out = sanitizeProps({
    feature_vector: vector,
    recipe_id: 'portrait-pop',
    scored_recipe_id: 'portrait-pop',
    applied_recipe_id: 'hdr-brights-darks',
    was_staged: '1',
    run_id: 'run-1',
    parent_run_id: 'run-0',
  })
  assert.ok(out)
  assert.equal(out.feature_vector, vector)
  assert.equal(String(out.feature_vector).split(',').length, 45)
  assert.equal(out.scored_recipe_id, 'portrait-pop')
  assert.equal(out.applied_recipe_id, 'hdr-brights-darks')
  assert.equal(out.was_staged, '1')
})

test('sanitizeProps still truncates non-vector strings at 200 chars', () => {
  const out = sanitizeProps({ scene_labels: 'word '.repeat(60), feature_vector: '0.00,'.repeat(44) + '0.00' })
  assert.ok(out)
  assert.equal(String(out.scene_labels).length, 200)
  assert.equal(String(out.feature_vector).split(',').length, 45)
})

test('sanitizeProps rejects non-objects and empty results', () => {
  assert.equal(sanitizeProps(null), null)
  assert.equal(sanitizeProps([1, 2]), null)
  assert.equal(sanitizeProps({}), null)
})

test('tagTestTelemetry marks iOS build-50 rows and leaves store builds alone', () => {
  const tagged = tagTestTelemetry({
    app: 'photo-recipes',
    platform: 'ios',
    event: 'session_start',
    anon_id: 'ABCDEFGH-1',
    session_id: 's1',
    props: { app_version: '2.0', build: '50' },
    ip_hash: null,
  })
  assert.equal(tagged.props?.is_test, 1)
  const store = tagTestTelemetry({
    app: 'photo-recipes',
    platform: 'ios',
    event: 'session_start',
    anon_id: 'ABCDEFGH-1',
    session_id: 's1',
    props: { app_version: '2.0', build: '201' },
    ip_hash: null,
  })
  assert.equal(store.props?.is_test, undefined)
})
