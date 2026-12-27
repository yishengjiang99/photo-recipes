/**
 * Remote config for the iOS recipe scorer (see docs/remote-config.md).
 *
 * Serves the JSON scorer's weights / thresholds as versioned data via
 * GET /api/scorer-weights. The app fetches the payload at session start,
 * validates it against its feature schema, caches the last good copy, and
 * falls back to its bundled weights on any failure — so this endpoint can
 * never break scoring; worst case it is ignored.
 *
 * The payload lives in server/scorer-weights.json (single source of truth,
 * bundled into server-dist at build time). Its model values must stay
 * numerically identical to the app's bundled fallback
 * (ios/PhotoRecipes/Resources/recipe-scorer-v1.json) until a deliberate
 * retune is published — scorerWeights.test.ts pins that equivalence.
 */
import type { Express } from 'express'
import payloadJson from './scorer-weights.json' with { type: 'json' }

export type ScorerWeightsModel = {
  schemaVersion: number
  temperature: number
  intentBonus: number
  featureOrder: string[]
  recipes: Record<string, { bias: number; weights: Record<string, number> }>
}

export type ScorerWeightsPayload = {
  version: string
  featureSchemaVersion: number
  model: ScorerWeightsModel
}

/** Weights versions are `YYYY-MM-DD.N` — lexicographic order == publish order. */
export const SCORER_WEIGHTS_VERSION_PATTERN = /^\d{4}-\d{2}-\d{2}\.\d+$/

function isFiniteNumber(v: unknown): v is number {
  return typeof v === 'number' && Number.isFinite(v)
}

function isPlainObject(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

/**
 * Structural sanity for a weights payload. Mirrors the iOS validator
 * (ScorerWeightsValidator) minus the app-side schema match: the payload
 * *declares* the feature schema it targets, and each app build decides
 * whether that target matches its own SceneFeatures version.
 * Returns the payload typed, or null when anything is off.
 */
export function validateScorerWeightsPayload(raw: unknown): ScorerWeightsPayload | null {
  if (!isPlainObject(raw)) return null
  const { version, featureSchemaVersion, model } = raw
  if (typeof version !== 'string' || !SCORER_WEIGHTS_VERSION_PATTERN.test(version)) return null
  if (!Number.isInteger(featureSchemaVersion) || (featureSchemaVersion as number) <= 0) return null
  if (!isPlainObject(model)) return null
  if (!Number.isInteger(model.schemaVersion) || (model.schemaVersion as number) <= 0) return null
  if (!isFiniteNumber(model.temperature) || model.temperature <= 0 || model.temperature > 10) return null
  if (!isFiniteNumber(model.intentBonus) || model.intentBonus < 0 || model.intentBonus > 20) return null
  if (
    !Array.isArray(model.featureOrder) ||
    model.featureOrder.length === 0 ||
    !model.featureOrder.every((f) => typeof f === 'string' && f.length > 0)
  ) {
    return null
  }
  if (new Set(model.featureOrder).size !== model.featureOrder.length) return null
  if (!isPlainObject(model.recipes)) return null
  const recipeIds = Object.keys(model.recipes)
  if (recipeIds.length === 0) return null
  const featureSet = new Set(model.featureOrder as string[])
  for (const id of recipeIds) {
    const entry = model.recipes[id]
    if (!isPlainObject(entry)) return null
    if (!isFiniteNumber(entry.bias) || Math.abs(entry.bias) > 100) return null
    if (!isPlainObject(entry.weights)) return null
    for (const [feature, w] of Object.entries(entry.weights)) {
      if (!featureSet.has(feature)) return null
      if (!isFiniteNumber(w) || Math.abs(w) > 100) return null
    }
  }
  return raw as unknown as ScorerWeightsPayload
}

const validatedPayload: ScorerWeightsPayload | null = validateScorerWeightsPayload(payloadJson)
if (!validatedPayload) {
  // Boot anyway: the endpoint 500s and every app keeps its bundled weights.
  console.error('[scorer-weights] server/scorer-weights.json failed validation — endpoint disabled')
}

/** The validated payload this process serves, or null when the file is bad. */
export function getScorerWeightsPayload(): ScorerWeightsPayload | null {
  return validatedPayload
}

export function mountScorerWeightsRoutes(app: Express) {
  app.get('/api/scorer-weights', (_req, res) => {
    const payload = getScorerWeightsPayload()
    if (!payload) {
      res.status(500).json({ error: 'scorer_weights_unavailable' })
      return
    }
    res.json(payload)
  })
}
