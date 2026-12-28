/**
 * Join auto_optimize_success rows to outcome events by run_id and parse the
 * 45-dim feature_vector logged on the success event.
 */
import {
  CAPTURE_WINDOW_SEC,
  FEATURE_DIM,
  MIN_FEATURES_V,
  SUCCESS_EVENT,
  TELEMETRY_FEATURE_VECTOR_MAX,
  TELEMETRY_MAX_PROP_STRING,
  isCandidate,
} from './contract.mjs'
import { isDevTelemetry, propNumber, propString } from './io.mjs'

export function parseFeatureVector(raw) {
  const text = raw == null ? '' : String(raw)
  // Historical ingest sliced ordinary strings at 200 chars. A complete 45-dim
  // vector is longer than that and shorter than TELEMETRY_FEATURE_VECTOR_MAX.
  const truncatedHint =
    text.length === TELEMETRY_MAX_PROP_STRING ||
    (text.length > TELEMETRY_MAX_PROP_STRING && text.length < TELEMETRY_FEATURE_VECTOR_MAX && text.split(',').length < FEATURE_DIM)
  if (!text) {
    return { ok: false, reason: 'missing_feature_vector', values: null, truncated: false }
  }
  const parts = text.split(',')
  const values = parts.map((p) => Number(p))
  const finite = values.every((n) => Number.isFinite(n))
  if (parts.length !== FEATURE_DIM || !finite) {
    return {
      ok: false,
      reason: truncatedHint || parts.length < FEATURE_DIM ? 'truncated_feature_vector' : 'malformed_feature_vector',
      values: null,
      truncated: truncatedHint || parts.length < FEATURE_DIM,
      length: parts.length,
      rawLength: text.length,
    }
  }
  return { ok: true, reason: null, values, truncated: false, length: FEATURE_DIM, rawLength: text.length }
}

export function isStagedSuccess(props) {
  if (propString(props, 'was_staged') === '1') return true
  const applied = propString(props, 'applied_recipe_id') || propString(props, 'recipe_id')
  const scored = propString(props, 'scored_recipe_id')
  return Boolean(scored && applied && scored !== applied)
}

export function parseTop3(raw) {
  const text = raw == null ? '' : String(raw).trim()
  if (!text) return []
  const out = []
  for (const part of text.split(',')) {
    const idx = part.lastIndexOf(':')
    if (idx <= 0) continue
    const recipeId = part.slice(0, idx)
    const probability = Number(part.slice(idx + 1))
    if (!recipeId || !Number.isFinite(probability)) continue
    out.push({ recipeId, probability })
  }
  return out
}

export function parseFeaturesV(props) {
  const n = propNumber(props, 'features_v')
  return n == null ? null : Math.trunc(n)
}

function outcomeBucket() {
  return {
    captured: [],
    undone: [],
    lookUndone: [],
    dialOverride: [],
    recipeSwitched: [],
    alsoTry: [],
    abandoned: [],
    verify: [],
  }
}

export function indexOutcomes(events) {
  const byRun = new Map()
  const ensure = (runId) => {
    if (!byRun.has(runId)) byRun.set(runId, outcomeBucket())
    return byRun.get(runId)
  }
  for (const ev of events) {
    const runId = propString(ev.props, 'run_id')
    if (!runId) continue
    if (ev.event === 'optimize_photo_captured') ensure(runId).captured.push(ev)
    else if (ev.event === 'optimize_undone') ensure(runId).undone.push(ev)
    else if (ev.event === 'look_undone') ensure(runId).lookUndone.push(ev)
    else if (ev.event === 'optimize_dial_override') ensure(runId).dialOverride.push(ev)
    else if (ev.event === 'optimize_recipe_switched') ensure(runId).recipeSwitched.push(ev)
    else if (ev.event === 'also_try_tap') ensure(runId).alsoTry.push(ev)
    else if (ev.event === 'optimize_capture_abandoned') ensure(runId).abandoned.push(ev)
    else if (ev.event === 'auto_optimize_verify') ensure(runId).verify.push(ev)
  }
  return byRun
}

export function joinSuccesses(events, { minFeaturesV = MIN_FEATURES_V, captureWindowSec = CAPTURE_WINDOW_SEC } = {}) {
  const usable = events.filter((ev) => !isDevTelemetry(ev.props || {}))
  const outcomes = indexOutcomes(usable)
  const successes = usable.filter((ev) => ev.event === SUCCESS_EVENT)
  const joined = []
  const drops = {
    missing_run_id: 0,
    missing_recipe_id: 0,
    non_candidate_recipe: 0,
    missing_features_v: 0,
    features_v_below_min: 0,
    truncated_feature_vector: 0,
    malformed_feature_vector: 0,
    missing_feature_vector: 0,
    staged_pinned: 0,
  }
  const featuresV = {}

  for (const ev of successes) {
    const props = ev.props || {}
    const runId = propString(props, 'run_id')
    const recipeId = propString(props, 'recipe_id')
    const featuresVNum = parseFeaturesV(props)
    const key = featuresVNum == null ? 'missing' : String(featuresVNum)
    featuresV[key] = (featuresV[key] || 0) + 1

    if (!runId) {
      drops.missing_run_id++
      continue
    }
    if (!recipeId) {
      drops.missing_recipe_id++
      continue
    }
    if (isStagedSuccess(props)) {
      drops.staged_pinned++
      continue
    }
    if (!isCandidate(recipeId)) {
      drops.non_candidate_recipe++
      continue
    }
    if (featuresVNum == null) {
      drops.missing_features_v++
      continue
    }
    if (featuresVNum < minFeaturesV) {
      drops.features_v_below_min++
      continue
    }
    const parsed = parseFeatureVector(propString(props, 'feature_vector'))
    if (!parsed.ok) {
      drops[parsed.reason] = (drops[parsed.reason] || 0) + 1
      continue
    }

    const bucket = outcomes.get(runId) || outcomeBucket()
    const captured = bucket.captured.filter((c) => {
      const sec = propNumber(c.props, 'seconds_after_ready')
      return sec == null || (sec >= 0 && sec <= captureWindowSec)
    })

    const top3 = parseTop3(propString(props, 'top3'))
    const appliedRecipeId = propString(props, 'applied_recipe_id') || recipeId
    const scoredRecipeId =
      propString(props, 'scored_recipe_id') || top3[0]?.recipeId || recipeId

    joined.push({
      runId,
      t: ev.t,
      recipeId: appliedRecipeId,
      appliedRecipeId,
      scoredRecipeId,
      wasStaged: false,
      featuresV: featuresVNum,
      features: parsed.values,
      top3,
      coachOnly: propString(props, 'coach_only') === '1',
      trigger: propString(props, 'trigger'),
      parentRunId: propString(props, 'parent_run_id'),
      verifyResidualEv: propNumber(props, 'verify_residual_ev'),
      outcomes: {
        captured,
        undone: bucket.undone,
        lookUndone: bucket.lookUndone,
        dialOverride: bucket.dialOverride,
        recipeSwitched: bucket.recipeSwitched,
        alsoTry: bucket.alsoTry,
        abandoned: bucket.abandoned,
        verify: bucket.verify,
      },
    })
  }

  return {
    successes: successes.length,
    joined,
    drops,
    featuresV,
    outcomesIndexed: outcomes.size,
  }
}

export function hasAnyOutcome(row) {
  const o = row.outcomes
  return (
    o.captured.length +
      o.undone.length +
      (o.lookUndone?.length || 0) +
      o.dialOverride.length +
      o.recipeSwitched.length +
      o.alsoTry.length +
      o.abandoned.length >
    0
  )
}
