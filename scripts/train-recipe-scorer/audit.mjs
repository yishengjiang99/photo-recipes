#!/usr/bin/env node
/**
 * Pre-training data audit. Summarizes labeled counts, join rate, class
 * imbalance, features_v distribution, top-1 exposure frequency, and
 * truncated feature_vector rows before any training run.
 *
 * Usage:
 *   node scripts/train-recipe-scorer/audit.mjs --in events.jsonl [--weights weights.json] [--json]
 */
import { writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { AUTO_SELECT_CANDIDATES, MIN_FEATURES_V, TELEMETRY_FEATURE_VECTOR_MAX, TELEMETRY_MAX_PROP_STRING } from './contract.mjs'
import { applyDebiasWeights, top1ExposureFrequency } from './debias.mjs'
import { loadEventsFromFile, loadEventsFromMysql, parseArgv } from './io.mjs'
import { hasAnyOutcome, joinSuccesses } from './join.mjs'
import { labelJoinedRows, loadWeights } from './labels.mjs'

export function auditEvents(events, weights) {
  const minFeaturesV = weights.minFeaturesV ?? MIN_FEATURES_V
  const joined = joinSuccesses(events, {
    minFeaturesV,
    captureWindowSec: weights.captureWindowSec,
  })
  const labeled = labelJoinedRows(joined.joined, weights)
  const debiased = applyDebiasWeights(labeled, joined.joined, weights)
  const included = debiased.rows.filter((r) => r.include)
  const ruleCounts = {}
  for (const row of debiased.rows) {
    ruleCounts[row.rule] = (ruleCounts[row.rule] || 0) + 1
  }
  const labeledPerRecipe = Object.fromEntries(AUTO_SELECT_CANDIDATES.map((id) => [id, 0]))
  for (const row of included) labeledPerRecipe[row.label] = (labeledPerRecipe[row.label] || 0) + 1

  const labeledCounts = Object.values(labeledPerRecipe)
  const nonzero = labeledCounts.filter((n) => n > 0)
  const maxC = nonzero.length ? Math.max(...nonzero) : 0
  const minC = nonzero.length ? Math.min(...nonzero) : 0
  const totalLabeled = included.length
  const entropy = shannon(labeledCounts, totalLabeled)

  const joinedOutcomes = joined.joined.filter(hasAnyOutcome).length
  const lookUndoJoins = joined.joined.filter((r) => (r.outcomes.lookUndone || []).length > 0).length
  const recipeUndoJoins = joined.joined.filter((r) => r.outcomes.undone.length > 0).length
  const exposure = top1ExposureFrequency(joined.joined)
  const top1Shares = Object.values(exposure.frequency).map((x) => x.share)
  const maxShare = top1Shares.length ? Math.max(...top1Shares) : 0

  const warnings = []
  if ((joined.drops.truncated_feature_vector || 0) > 0) {
    warnings.push(
      `${joined.drops.truncated_feature_vector} success rows have a truncated feature_vector. ` +
        `POST /api/telemetry historically capped every string at ${TELEMETRY_MAX_PROP_STRING} chars; ` +
        `a 45-dim %.2f vector is typically longer than that. Current ingest keeps feature_vector up to ${TELEMETRY_FEATURE_VECTOR_MAX} chars.`,
    )
  }
  if ((joined.drops.staged_pinned || 0) > 0) {
    warnings.push(
      `${joined.drops.staged_pinned} success rows applied a staged/pinned recipe and were excluded from scorer training.`,
    )
  }
  if ((joined.drops.features_v_below_min || 0) > 0) {
    warnings.push(
      `${joined.drops.features_v_below_min} rows have features_v < ${minFeaturesV} and were dropped (motion features changed meaning in v4).`,
    )
  }
  if (maxShare >= 0.45) {
    warnings.push(
      `Top-1 exposure is concentrated (max share ${(maxShare * 100).toFixed(1)}%). Train with IPW enabled.`,
    )
  }
  if (minC === 0) {
    warnings.push('At least one auto-select recipe has zero labeled rows.')
  } else if (maxC / minC >= 4) {
    warnings.push(`Class imbalance max/min = ${(maxC / minC).toFixed(2)}.`)
  }
  if (joined.successes && joinedOutcomes / Math.max(joined.joined.length, 1) < 0.3) {
    warnings.push('Outcome join rate is below 30% of usable successes.')
  }

  return {
    successes: joined.successes,
    usableSuccesses: joined.joined.length,
    drops: joined.drops,
    featuresV: joined.featuresV,
    outcomeJoinRate: joined.joined.length ? joinedOutcomes / joined.joined.length : 0,
    joinedOutcomes,
    lookUndoJoins,
    recipeUndoJoins,
    ruleCounts,
    labeledRows: totalLabeled,
    labeledPerRecipe,
    classImbalance: {
      max: maxC,
      min: minC,
      maxOverMin: minC ? maxC / minC : null,
      entropy,
    },
    top1Exposure: exposure,
    ipwEnabled: weights.ipw?.enabled !== false,
    warnings,
  }
}

function shannon(counts, total) {
  if (!total) return 0
  let h = 0
  for (const c of counts) {
    if (!c) continue
    const p = c / total
    h -= p * Math.log2(p)
  }
  return h
}

export function formatAuditReport(report) {
  const lines = []
  lines.push('Recipe scorer pre-training audit')
  lines.push('================================')
  lines.push(`auto_optimize_success rows: ${report.successes}`)
  lines.push(`usable successes (schema + vector): ${report.usableSuccesses}`)
  lines.push(`outcome join rate: ${(report.outcomeJoinRate * 100).toFixed(1)}% (${report.joinedOutcomes}/${report.usableSuccesses})`)
  lines.push(`optimize_undone joins: ${report.recipeUndoJoins}`)
  lines.push(`look_undone joins: ${report.lookUndoJoins}`)
  lines.push(`labeled training rows: ${report.labeledRows}`)
  lines.push('')
  lines.push('features_v distribution (all success rows):')
  for (const [k, v] of Object.entries(report.featuresV).sort()) lines.push(`  v${k}: ${v}`)
  lines.push('')
  lines.push('drop reasons:')
  for (const [k, v] of Object.entries(report.drops)) lines.push(`  ${k}: ${v}`)
  lines.push('')
  lines.push('label rules:')
  for (const [k, v] of Object.entries(report.ruleCounts).sort()) lines.push(`  ${k}: ${v}`)
  lines.push('')
  lines.push('labeled rows per recipe:')
  for (const id of AUTO_SELECT_CANDIDATES) {
    lines.push(`  ${id}: ${report.labeledPerRecipe[id] || 0}`)
  }
  lines.push(
    `class imbalance: max=${report.classImbalance.max} min=${report.classImbalance.min} max/min=${
      report.classImbalance.maxOverMin == null ? 'n/a' : report.classImbalance.maxOverMin.toFixed(2)
    } entropy=${report.classImbalance.entropy.toFixed(3)} bits`,
  )
  lines.push('')
  lines.push('top-1 exposure frequency (applied recipe_id on usable successes):')
  for (const id of AUTO_SELECT_CANDIDATES) {
    const row = report.top1Exposure.frequency[id]
    lines.push(`  ${id}: ${row.count} (${(row.share * 100).toFixed(1)}%)`)
  }
  lines.push(`IPW enabled: ${report.ipwEnabled ? 'yes' : 'no'}`)
  if (report.warnings.length) {
    lines.push('')
    lines.push('warnings:')
    for (const w of report.warnings) lines.push(`  - ${w}`)
  }
  return `${lines.join('\n')}\n`
}

async function main() {
  const args = parseArgv(process.argv.slice(2))
  const weights = loadWeights(args.weights)
  let events
  if (args.mysql) events = await loadEventsFromMysql({ days: Number(args.days || 30) })
  else if (args.in) events = loadEventsFromFile(args.in)
  else {
    console.error('Usage: node scripts/train-recipe-scorer/audit.mjs --in events.jsonl | --mysql [--days 30] [--json] [--out report.txt]')
    process.exit(1)
  }
  const report = auditEvents(events, weights)
  const text = args.json ? `${JSON.stringify(report, null, 2)}\n` : formatAuditReport(report)
  if (args.out) writeFileSync(args.out, text)
  process.stdout.write(text)
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main().catch((err) => {
    console.error(err.message || err)
    process.exit(1)
  })
}
