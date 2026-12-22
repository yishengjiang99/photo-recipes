#!/usr/bin/env node
/**
 * Join auto_optimize_success to outcome events by run_id and write
 * training CSV columns: f0..f44,label,weight
 *
 * Usage:
 *   node scripts/train-recipe-scorer/export.mjs --in events.jsonl --out train.csv [--meta train.meta.jsonl]
 *   node scripts/train-recipe-scorer/export.mjs --mysql --days 30 --out train.csv
 */
import { writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { MIN_FEATURES_V } from './contract.mjs'
import { formatCsv, formatMetaJsonl } from './csv.mjs'
import { applyDebiasWeights } from './debias.mjs'
import { loadEventsFromFile, loadEventsFromMysql, parseArgv } from './io.mjs'
import { joinSuccesses } from './join.mjs'
import { labelJoinedRows, loadWeights } from './labels.mjs'

export function exportTrainingRows(events, weights) {
  const joined = joinSuccesses(events, {
    minFeaturesV: weights.minFeaturesV ?? MIN_FEATURES_V,
    captureWindowSec: weights.captureWindowSec,
  })
  const labeled = labelJoinedRows(joined.joined, weights)
  const debiased = applyDebiasWeights(labeled, joined.joined, weights)
  return {
    joined,
    rows: debiased.rows,
    included: debiased.rows.filter((r) => r.include),
    exposure: debiased.exposure,
  }
}

async function main() {
  const args = parseArgv(process.argv.slice(2))
  if (!args.out || (!args.in && !args.mysql)) {
    console.error('Usage: node scripts/train-recipe-scorer/export.mjs --in events.jsonl --out train.csv [--meta train.meta.jsonl] [--weights weights.json]')
    process.exit(1)
  }
  const weights = loadWeights(args.weights)
  const events = args.mysql
    ? await loadEventsFromMysql({ days: Number(args.days || 30) })
    : loadEventsFromFile(args.in)
  const exported = exportTrainingRows(events, weights)
  writeFileSync(args.out, formatCsv(exported.rows))
  if (args.meta) writeFileSync(args.meta, formatMetaJsonl(exported.rows))
  console.error(
    `wrote ${exported.included.length} labeled rows to ${args.out}` +
      (args.meta ? ` (meta ${args.meta})` : ''),
  )
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main().catch((err) => {
    console.error(err.message || err)
    process.exit(1)
  })
}
