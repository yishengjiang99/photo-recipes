/**
 * Tiny multinomial logistic regression, temperature scaling, and
 * selective-prediction metrics. No third-party ML deps — CI stays Node-only.
 */
import { AUTO_SELECT_CANDIDATES, FEATURE_DIM } from './contract.mjs'

export function mulberry32(seed) {
  let a = seed >>> 0
  return function rand() {
    a |= 0
    a = (a + 0x6d2b79f5) | 0
    let t = Math.imul(a ^ (a >>> 15), 1 | a)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

export function softmax(logits, temperature = 1) {
  const t = Math.max(temperature, 1e-3)
  const scaled = logits.map((z) => z / t)
  const max = Math.max(...scaled)
  const exps = scaled.map((z) => Math.exp(z - max))
  const sum = exps.reduce((a, b) => a + b, 0)
  return exps.map((e) => e / sum)
}

export function logitsFor(model, features) {
  const { classes, weights, bias } = model
  return classes.map((_, c) => {
    let z = bias[c]
    const w = weights[c]
    for (let i = 0; i < FEATURE_DIM; i++) z += w[i] * features[i]
    return z
  })
}

export function predictProbs(model, features, temperature = model.temperature ?? 1) {
  return softmax(logitsFor(model, features), temperature)
}

export function argmax(values) {
  let best = 0
  for (let i = 1; i < values.length; i++) if (values[i] > values[best]) best = i
  return best
}

export function trainMultinomialLogReg(rows, {
  classes = AUTO_SELECT_CANDIDATES,
  epochs = 400,
  lr = 0.15,
  l2 = 0.001,
  seed = 7,
} = {}) {
  const rand = mulberry32(seed)
  const C = classes.length
  const classIndex = Object.fromEntries(classes.map((id, i) => [id, i]))
  const weights = Array.from({ length: C }, () => Array.from({ length: FEATURE_DIM }, () => (rand() - 0.5) * 0.05))
  const bias = Array.from({ length: C }, () => 0)
  const usable = rows.filter((r) => classIndex[r.label] != null && r.features?.length === FEATURE_DIM)
  if (!usable.length) throw new Error('no usable training rows')

  for (let epoch = 0; epoch < epochs; epoch++) {
    const gradW = Array.from({ length: C }, () => Array(FEATURE_DIM).fill(0))
    const gradB = Array(C).fill(0)
    let weightSum = 0
    for (const row of usable) {
      const w = row.weight == null ? 1 : row.weight
      if (!(w > 0)) continue
      weightSum += w
      const logits = classes.map((_, c) => {
        let z = bias[c]
        for (let i = 0; i < FEATURE_DIM; i++) z += weights[c][i] * row.features[i]
        return z
      })
      const probs = softmax(logits, 1)
      const y = classIndex[row.label]
      for (let c = 0; c < C; c++) {
        const err = (probs[c] - (c === y ? 1 : 0)) * w
        gradB[c] += err
        for (let i = 0; i < FEATURE_DIM; i++) gradW[c][i] += err * row.features[i]
      }
    }
    const scale = weightSum || 1
    for (let c = 0; c < C; c++) {
      bias[c] -= lr * (gradB[c] / scale)
      for (let i = 0; i < FEATURE_DIM; i++) {
        weights[c][i] -= lr * (gradW[c][i] / scale + l2 * weights[c][i])
      }
    }
  }

  return { classes, weights, bias, temperature: 1, featureDim: FEATURE_DIM }
}

export function nll(model, rows, temperature = model.temperature ?? 1) {
  const classIndex = Object.fromEntries(model.classes.map((id, i) => [id, i]))
  let total = 0
  let wsum = 0
  for (const row of rows) {
    const y = classIndex[row.label]
    if (y == null) continue
    const w = row.weight == null ? 1 : row.weight
    const p = predictProbs(model, row.features, temperature)[y]
    total += -Math.log(Math.max(p, 1e-12)) * w
    wsum += w
  }
  return wsum ? total / wsum : 0
}

export function accuracy(model, rows, temperature = model.temperature ?? 1) {
  let correct = 0
  let n = 0
  for (const row of rows) {
    const probs = predictProbs(model, row.features, temperature)
    const pred = model.classes[argmax(probs)]
    if (pred === row.label) correct++
    n++
  }
  return n ? correct / n : 0
}

export function expectedCalibrationError(model, rows, temperature = model.temperature ?? 1, bins = 10) {
  const bucket = Array.from({ length: bins }, () => ({ conf: 0, acc: 0, n: 0 }))
  for (const row of rows) {
    const probs = predictProbs(model, row.features, temperature)
    const idx = argmax(probs)
    const conf = probs[idx]
    const b = Math.min(bins - 1, Math.floor(conf * bins))
    bucket[b].conf += conf
    bucket[b].acc += model.classes[idx] === row.label ? 1 : 0
    bucket[b].n++
  }
  let ece = 0
  const n = rows.length || 1
  for (const b of bucket) {
    if (!b.n) continue
    ece += (b.n / n) * Math.abs(b.acc / b.n - b.conf / b.n)
  }
  return ece
}

/** 1-D temperature search on held-out NLL. */
export function fitTemperature(model, rows, { minT = 0.05, maxT = 10, steps = 40 } = {}) {
  let bestT = 1
  let best = nll(model, rows, 1)
  for (let i = 0; i <= steps; i++) {
    const t = minT * (maxT / minT) ** (i / steps)
    const loss = nll(model, rows, t)
    if (loss < best) {
      best = loss
      bestT = t
    }
  }
  // Local refine around the winner.
  for (const delta of [-0.05, -0.02, 0.02, 0.05]) {
    const t = Math.max(minT, bestT + delta)
    const loss = nll(model, rows, t)
    if (loss < best) {
      best = loss
      bestT = t
    }
  }
  return { temperature: bestT, nll: best }
}

export const DEFAULT_SELECTIVE_THRESHOLDS = [0.35, 0.4, 0.45, 0.5, 0.55, 0.6, 0.65]

/**
 * Accuracy vs coverage at max-probability thresholds.
 * Predictions below the threshold are selective abstentions — on device
 * those frames fall back to JSONRecipeScorer.
 */
export function selectivePrediction(model, rows, {
  temperature = model.temperature ?? 1,
  thresholds = DEFAULT_SELECTIVE_THRESHOLDS,
} = {}) {
  return thresholds.map((threshold) => {
    let covered = 0
    let correct = 0
    for (const row of rows) {
      const probs = predictProbs(model, row.features, temperature)
      const idx = argmax(probs)
      const conf = probs[idx]
      if (conf < threshold) continue
      covered++
      if (model.classes[idx] === row.label) correct++
    }
    return {
      threshold,
      coverage: rows.length ? covered / rows.length : 0,
      accuracy: covered ? correct / covered : null,
      abstainRate: rows.length ? 1 - covered / rows.length : 0,
      fallback: 'JSONRecipeScorer',
    }
  })
}

export function splitRows(rows, { valFraction = 0.25, seed = 11 } = {}) {
  const rand = mulberry32(seed)
  const copy = rows.slice()
  for (let i = copy.length - 1; i > 0; i--) {
    const j = Math.floor(rand() * (i + 1))
    ;[copy[i], copy[j]] = [copy[j], copy[i]]
  }
  const nVal = Math.max(1, Math.round(copy.length * valFraction))
  return { train: copy.slice(nVal), val: copy.slice(0, nVal) }
}

export function jsonTop1Accuracy(metaRows, labelByRun) {
  let n = 0
  let correct = 0
  for (const row of metaRows) {
    const top = row.top3?.[0]?.recipeId
    const label = labelByRun.get(row.run_id) || row.label
    if (!top || !label) continue
    n++
    if (top === label) correct++
  }
  return { n, accuracy: n ? correct / n : null }
}
