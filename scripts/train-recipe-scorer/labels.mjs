/**
 * Weak-supervision labels from joined outcome events.
 *
 * `label` is always a winning auto-select recipe id (multinomial training).
 * Negative-only outcomes (undo, abandon, exposure-only override without a
 * capture) are excluded from the CSV and counted in the audit.
 */
import { readFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { isCandidate } from './contract.mjs'
import { propNumber, propString } from './io.mjs'

const DEFAULT_WEIGHTS_PATH = path.join(path.dirname(fileURLToPath(import.meta.url)), 'weights.json')

export function loadWeights(filePath = DEFAULT_WEIGHTS_PATH) {
  return JSON.parse(readFileSync(filePath, 'utf8'))
}

export function isAutoAppliedLookUndo(ev) {
  const props = ev?.props || {}
  const auto = propString(props, 'auto_applied')
  if (auto === '0') return false
  if (auto === '1') return true
  const source = propString(props, 'source')
  return source === 'undo' || source === 'chip' || source === ''
}

export function classifyDialOverride(overrideEvent, successRow, weights) {
  const cfg = weights.dialOverride || {}
  const props = overrideEvent?.props || {}
  const recipeUnchanged = propString(props, 'recipe_unchanged')
  const exposureDelta = propNumber(props, 'exposure_delta_stops')
  const shutterDelta = propNumber(props, 'shutter_delta_stops')
  const isoDelta = propNumber(props, 'iso_delta_stops')
  const evDelta = propNumber(props, 'ev_delta')
  const wbDelta = propNumber(props, 'wb_kelvin_delta')
  const absStops = Math.max(
    Math.abs(exposureDelta ?? 0),
    Math.abs(shutterDelta ?? 0),
    Math.abs(isoDelta ?? 0),
    Math.abs(evDelta ?? 0),
  )
  const residual = successRow.verifyResidualEv
  const exposureMiss =
    absStops >= (cfg.exposureMissAbsStops ?? 0.25) ||
    Math.abs(wbDelta ?? 0) >= (cfg.wbKelvinAbs ?? 150) ||
    (residual != null && Math.abs(residual) >= (cfg.exposureMissAbsStops ?? 0.25))

  if (recipeUnchanged === '0') {
    return { kind: 'recipe_changed', exposureMiss, recipeUnchanged, absStops }
  }
  if (exposureMiss) {
    return { kind: 'exposure_miss', exposureMiss, recipeUnchanged, absStops }
  }
  return { kind: 'incidental', exposureMiss, recipeUnchanged, absStops }
}

function ruleWeight(weights, rule) {
  const spec = weights.rules?.[rule]
  if (!spec) return { include: false, weight: 0 }
  return { include: spec.include !== false && (spec.weight ?? 0) > 0, weight: spec.weight ?? 0 }
}

export function labelJoinedRow(row, weights) {
  if (row.wasStaged) {
    return decision(row, weights, 'staged_pinned', null, 'staged_pinned')
  }
  const applied = row.appliedRecipeId || row.recipeId
  const o = row.outcomes

  if (o.undone.length) {
    return decision(row, weights, 'undo', null)
  }

  // Auto-applied look undo is a rejection of the AO result when the user did
  // not go on to capture. A later capture still wins: clearing a look is not
  // automatically a recipe miss. Manual (auto_applied=0) look clears are ignored.
  const autoLookUndo = (o.lookUndone || []).some((ev) => isAutoAppliedLookUndo(ev))
  if (autoLookUndo && !o.captured.length && !o.recipeSwitched.length && !o.alsoTry.length) {
    return decision(row, weights, 'look_undo', null)
  }

  if (o.recipeSwitched.length) {
    const sw = o.recipeSwitched[o.recipeSwitched.length - 1]
    const toId = propString(sw.props, 'to_recipe_id')
    if (isCandidate(toId)) return decision(row, weights, 'recipe_switched', toId)
    return decision(row, weights, 'recipe_switched', null, 'switch_to_library_only')
  }

  if (o.alsoTry.length) {
    const tap = o.alsoTry[o.alsoTry.length - 1]
    const runnerUp = propString(tap.props, 'recipe_id')
    if (isCandidate(runnerUp)) return decision(row, weights, 'also_try_tap', runnerUp)
    return decision(row, weights, 'also_try_tap', null, 'also_try_non_candidate')
  }

  const captured = o.captured.length > 0
  const override = o.dialOverride.length ? o.dialOverride[o.dialOverride.length - 1] : null
  const overrideClass = override ? classifyDialOverride(override, row, weights) : null

  if (captured && overrideClass) {
    if (overrideClass.kind === 'recipe_changed') {
      return decision(row, weights, 'dial_override_recipe_changed', null)
    }
    if (
      overrideClass.kind === 'exposure_miss' &&
      weights.dialOverride?.treatUnchangedRecipeCaptureAsPositive !== false
    ) {
      return decision(row, weights, 'capture_after_exposure_override', applied)
    }
    return decision(row, weights, 'capture_after_incidental_override', applied)
  }

  if (captured) return decision(row, weights, 'capture_clean', applied)

  if (overrideClass) {
    if (overrideClass.kind === 'recipe_changed') {
      return decision(row, weights, 'dial_override_recipe_changed', null)
    }
    return decision(row, weights, 'dial_override_only', null)
  }

  if (o.abandoned.length) return decision(row, weights, 'abandoned', null)
  return decision(row, weights, 'unlabeled', null)
}

function decision(row, weights, rule, label, dropReason = null) {
  const spec = ruleWeight(weights, rule)
  let weight = spec.weight
  if (row.coachOnly) weight *= weights.coachOnlyMultiplier ?? 1
  const include = Boolean(spec.include && label && isCandidate(label) && !dropReason)
  return {
    runId: row.runId,
    appliedRecipeId: row.recipeId,
    label: include ? label : null,
    rule,
    include,
    ruleWeight: spec.weight,
    weight: include ? weight : 0,
    dropReason: include ? null : dropReason || (spec.include ? 'no_winner_label' : 'rule_excluded'),
    coachOnly: row.coachOnly,
    featuresV: row.featuresV,
    features: row.features,
    top3: row.top3,
    verifyResidualEv: row.verifyResidualEv,
  }
}

export function labelJoinedRows(joined, weights) {
  return joined.map((row) => labelJoinedRow(row, weights))
}
