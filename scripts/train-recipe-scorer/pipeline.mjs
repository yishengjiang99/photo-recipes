#!/usr/bin/env node
/**
 * Audit → export → train/calibrate in one shot.
 *
 *   node scripts/train-recipe-scorer/pipeline.mjs --in events.jsonl --out-dir /tmp/scorer-run
 */
import { mkdirSync, writeFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { auditEvents, formatAuditReport } from './audit.mjs'
import { formatCsv, formatMetaJsonl } from './csv.mjs'
import { exportTrainingRows } from './export.mjs'
import { loadEventsFromFile, loadEventsFromMysql, parseArgv } from './io.mjs'
import { loadWeights } from './labels.mjs'
import { trainAndEvaluate } from './train.mjs'

async function main() {
  const args = parseArgv(process.argv.slice(2))
  if (!args['out-dir'] || (!args.in && !args.mysql)) {
    console.error('Usage: node scripts/train-recipe-scorer/pipeline.mjs --in events.jsonl --out-dir DIR')
    process.exit(1)
  }
  const weights = loadWeights(args.weights)
  const events = args.mysql
    ? await loadEventsFromMysql({ days: Number(args.days || 30) })
    : loadEventsFromFile(args.in)
  mkdirSync(args['out-dir'], { recursive: true })

  const report = auditEvents(events, weights)
  writeFileSync(path.join(args['out-dir'], 'audit.txt'), formatAuditReport(report))
  writeFileSync(path.join(args['out-dir'], 'audit.json'), `${JSON.stringify(report, null, 2)}\n`)

  const exported = exportTrainingRows(events, weights)
  const csvPath = path.join(args['out-dir'], 'train.csv')
  const metaPath = path.join(args['out-dir'], 'train.meta.jsonl')
  writeFileSync(csvPath, formatCsv(exported.rows))
  writeFileSync(metaPath, formatMetaJsonl(exported.rows))

  if (exported.included.length >= 8) {
    const meta = exported.included.map((r) => ({
      run_id: r.runId,
      label: r.label,
      top3: r.top3,
    }))
    const trained = trainAndEvaluate(
      exported.included.map((r) => ({ features: r.features, label: r.label, weight: r.weight })),
      { meta },
    )
    writeFileSync(path.join(args['out-dir'], 'model.json'), `${JSON.stringify(trained.model, null, 2)}\n`)
    const evalOut = { ...trained }
    delete evalOut.model
    writeFileSync(path.join(args['out-dir'], 'eval.json'), `${JSON.stringify(evalOut, null, 2)}\n`)
  } else {
    writeFileSync(
      path.join(args['out-dir'], 'eval.json'),
      `${JSON.stringify({ skipped: true, reason: 'fewer than 8 labeled rows', labeled: exported.included.length }, null, 2)}\n`,
    )
  }

  process.stdout.write(formatAuditReport(report))
  console.error(`pipeline outputs in ${args['out-dir']}`)
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main().catch((err) => {
    console.error(err.message || err)
    process.exit(1)
  })
}
