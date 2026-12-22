/**
 * Selection-bias measurement and inverse-propensity weighting.
 *
 * The logging policy is the on-device JSON scorer: it almost always applies
 * its top-1 recipe. Rare recipes are under-observed, so unweighted training
 * copies that bias. IPW uses the logged top-3 probability of the *applied*
 * recipe when present, otherwise the empirical top-1 exposure frequency.
 */
import { AUTO_SELECT_CANDIDATES } from './contract.mjs'

export function top1ExposureFrequency(joinedRows) {
  const counts = Object.fromEntries(AUTO_SELECT_CANDIDATES.map((id) => [id, 0]))
  let total = 0
  for (const row of joinedRows) {
    const id = row.recipeId || row.appliedRecipeId
    if (!(id in counts)) continue
    counts[id]++
    total++
  }
  const frequency = {}
  for (const id of AUTO_SELECT_CANDIDATES) {
    frequency[id] = {
      count: counts[id],
      share: total ? counts[id] / total : 0,
    }
  }
  return { total, counts, frequency }
}

export function loggedPropensity(row) {
  const applied = row.appliedRecipeId || row.recipeId
  const hit = (row.top3 || []).find((s) => s.recipeId === applied)
  if (hit && hit.probability > 0) return hit.probability
  return null
}

export function clip(value, min, max) {
  return Math.min(max, Math.max(min, value))
}

export function applyDebiasWeights(labeledRows, joinedRows, weights) {
  const exposure = top1ExposureFrequency(joinedRows)
  const ipwCfg = weights.ipw || {}
  const enabled = ipwCfg.enabled !== false
  const clipMin = ipwCfg.clipMin ?? 0.05
  const clipMax = ipwCfg.clipMax ?? 8
  const uniform = 1 / AUTO_SELECT_CANDIDATES.length

  const withIpw = labeledRows.map((row) => {
    const logged = loggedPropensity(row)
    const freq = exposure.frequency[row.appliedRecipeId]?.share || 0
    let propensity = null
    let propensitySource = 'none'
    if (ipwCfg.source !== 'frequency' && logged != null) {
      propensity = logged
      propensitySource = 'logged_top3'
    } else if (freq > 0) {
      propensity = freq
      propensitySource = 'exposure_frequency'
    } else {
      propensity = uniform
      propensitySource = 'uniform_fallback'
    }
    const rawIpw = enabled ? 1 / clip(propensity, clipMin, 1) : 1
    const ipw = enabled ? clip(rawIpw, 1 / clipMax, clipMax) : 1
    return {
      ...row,
      propensity,
      propensitySource,
      ipw,
      weight: row.include ? row.weight * ipw : 0,
    }
  })

  if (enabled && ipwCfg.normalizeMeanToOne !== false) {
    const included = withIpw.filter((r) => r.include)
    const mean = included.length
      ? included.reduce((s, r) => s + r.ipw, 0) / included.length
      : 1
    if (mean > 0) {
      for (const row of withIpw) {
        if (!row.include) continue
        row.ipw /= mean
        row.weight = row.ruleWeight * (row.coachOnly ? (weights.coachOnlyMultiplier ?? 1) : 1) * row.ipw
      }
    }
  }

  const balance = weights.classBalance || {}
  if (balance.enabled) {
    const counts = {}
    for (const row of withIpw) {
      if (!row.include) continue
      counts[row.label] = (counts[row.label] || 0) + 1
    }
    const n = withIpw.filter((r) => r.include).length
    const k = Object.keys(counts).length || 1
    const power = balance.power ?? 0.5
    for (const row of withIpw) {
      if (!row.include) continue
      const freq = (counts[row.label] || 1) / n
      const bal = (1 / k / freq) ** power
      row.classBalance = bal
      row.weight *= bal
    }
  }

  return { rows: withIpw, exposure }
}
