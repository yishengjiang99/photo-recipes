/**
 * Scorer weights remote config: payload validity, bundled-equivalence, and
 * the GET /api/scorer-weights endpoint shape. The equivalence test is the
 * guardrail that keeps the served weights numerically identical to the iOS
 * app's bundled fallback until a deliberate retune is published
 * (docs/remote-config.md).
 */
import assert from 'node:assert/strict'
import { after, before, describe, it } from 'node:test'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import type { Server } from 'node:http'
import express from 'express'
import {
  getScorerWeightsPayload,
  mountScorerWeightsRoutes,
  validateScorerWeightsPayload,
  SCORER_WEIGHTS_VERSION_PATTERN,
} from './scorerWeights.ts'

const __dirname = path.dirname(fileURLToPath(import.meta.url))

function bundledModel(): Record<string, unknown> {
  const raw = fs.readFileSync(
    path.resolve(__dirname, '../ios/PhotoRecipes/Resources/recipe-scorer-v1.json'),
    'utf8',
  )
  const parsed = JSON.parse(raw) as Record<string, unknown>
  delete parsed._comment
  return parsed
}

describe('scorer weights payload', () => {
  it('loads and validates', () => {
    const payload = getScorerWeightsPayload()
    assert.ok(payload, 'server/scorer-weights.json must validate at load')
  })

  it('carries a sortable date version and the current feature schema', () => {
    const payload = getScorerWeightsPayload()!
    assert.match(payload.version, SCORER_WEIGHTS_VERSION_PATTERN)
    // SceneFeatures.currentSchemaVersion in the iOS app. Bump both together.
    assert.equal(payload.featureSchemaVersion, 4)
  })

  it('model is numerically identical to the bundled iOS weights', () => {
    const payload = getScorerWeightsPayload()!
    assert.deepEqual(payload.model, bundledModel())
  })

  it('validator rejects malformed payloads', () => {
    const good = getScorerWeightsPayload()!
    const clone = () => JSON.parse(JSON.stringify(good)) as Record<string, any>

    assert.equal(validateScorerWeightsPayload(null), null)
    assert.equal(validateScorerWeightsPayload('nope'), null)

    const badVersion = clone()
    badVersion.version = 'v2'
    assert.equal(validateScorerWeightsPayload(badVersion), null)

    const badSchema = clone()
    badSchema.featureSchemaVersion = 0
    assert.equal(validateScorerWeightsPayload(badSchema), null)

    const badTemperature = clone()
    badTemperature.model.temperature = Number.NaN
    assert.equal(validateScorerWeightsPayload(badTemperature), null)

    const noRecipes = clone()
    noRecipes.model.recipes = {}
    assert.equal(validateScorerWeightsPayload(noRecipes), null)

    const unknownFeature = clone()
    unknownFeature.model.recipes['portrait-pop'].weights['sem.doesNotExist'] = 1.0
    assert.equal(validateScorerWeightsPayload(unknownFeature), null)

    const hugeWeight = clone()
    hugeWeight.model.recipes['portrait-pop'].weights['sem.person'] = 1e9
    assert.equal(validateScorerWeightsPayload(hugeWeight), null)
  })
})

describe('GET /api/scorer-weights', () => {
  let server: Server
  let base = ''

  before(async () => {
    const app = express()
    mountScorerWeightsRoutes(app)
    await new Promise<void>((resolve) => {
      server = app.listen(0, '127.0.0.1', () => resolve())
    })
    const addr = server.address()
    if (!addr || typeof addr === 'string') throw new Error('no port')
    base = `http://127.0.0.1:${addr.port}`
  })

  after(async () => {
    await new Promise<void>((resolve, reject) => {
      server.close((err) => (err ? reject(err) : resolve()))
    })
  })

  it('serves version, feature schema, and the model', async () => {
    const res = await fetch(`${base}/api/scorer-weights`)
    assert.equal(res.status, 200)
    const body = (await res.json()) as Record<string, any>
    assert.match(body.version, SCORER_WEIGHTS_VERSION_PATTERN)
    assert.equal(body.featureSchemaVersion, 4)
    assert.equal(body.model.schemaVersion, 1)
    assert.equal(body.model.temperature, 1.0)
    assert.equal(body.model.intentBonus, 4.0)
    assert.equal(body.model.featureOrder.length, 45)
    assert.equal(body.model.recipes['hdr-brights-darks'].bias, -0.8)
    assert.equal(body.model.recipes['portrait-pop'].weights['subject.kind.face'], 3.0)
  })
})
