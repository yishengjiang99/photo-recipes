#!/usr/bin/env node
/**
 * Train a tiny multinomial recipe scorer from export CSV, temperature-scale
 * on a held-out split, and report accuracy-vs-coverage around the 0.5
 * JSONRecipeScorer fallback threshold.
 *
 * Usage:
 *   node scripts/train-recipe-scorer/train.mjs --csv train.csv --out-dir /tmp/scorer-run [--meta train.meta.jsonl]
 *
 * Writes model.json + eval.json. Does not write RecipeScorer.mlmodel
 * (trained weights stay out of git). Convert later with coremltools if needed.
 */
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { parseCsv } from './csv.mjs'
import {
  accuracy,
  expectedCalibrationError,
  fitTemperature,
  jsonTop1Accuracy,
  nll,
  selectivePrediction,
  splitRows,
  trainMultinomialLogReg,
} from './model.mjs'
import { parseArgv } from './io.mjs'

export function trainAndEvaluate(rows, { meta = [], seed = 11 } = {}) {
  if (rows.length < 8) throw new Error(`need at least 8 labeled rows, got ${rows.length}`)
  const { train, val } = splitRows(rows, { valFraction: 0.25, seed })
  const model = trainMultinomialLogReg(train, { seed })
  const uncalibrated = {
    nll: nll(model, val, 1),
    accuracy: accuracy(model, val, 1),
    ece: expectedCalibrationError(model, val, 1),
  }
  const fit = fitTemperature(model, val)
  model.temperature = fit.temperature
  const calibrated = {
    temperature: fit.temperature,
    nll: nll(model, val, fit.temperature),
    accuracy: accuracy(model, val, fit.temperature),
    ece: expectedCalibrationError(model, val, fit.temperature),
  }
  const selective = selectivePrediction(model, val, { temperature: fit.temperature })
  const aroundHalf = selective.filter((r) => r.threshold >= 0.45 && r.threshold <= 0.55)
  let jsonBaseline = null
  if (meta.length) {
    const labelByRun = new Map(meta.map((m) => [m.run_id, m.label]))
    jsonBaseline = jsonTop1Accuracy(meta, labelByRun)
  }
  return {
    model,
    trainRows: train.length,
    valRows: val.length,
    uncalibrated,
    calibrated,
    selective,
    fallbackThresholdNote:
      'Compare max-probability thresholds around 0.5. Below-threshold frames should fall back to JSONRecipeScorer.',
    aroundHalf,
    jsonBaseline,
  }
}

function loadMeta(filePath) {
  if (!filePath) return []
  return readFileSync(filePath, 'utf8')
    .split(/\r?\n/)
    .filter(Boolean)
    .map((line) => JSON.parse(line))
}

async function main() {
  const args = parseArgv(process.argv.slice(2))
  if (!args.csv || !args['out-dir']) {
    console.error('Usage: node scripts/train-recipe-scorer/train.mjs --csv train.csv --out-dir DIR [--meta train.meta.jsonl]')
    process.exit(1)
  }
  const rows = parseCsv(readFileSync(args.csv, 'utf8'))
  const result = trainAndEvaluate(rows, { meta: loadMeta(args.meta) })
  mkdirSync(args['out-dir'], { recursive: true })
  writeFileSync(path.join(args['out-dir'], 'model.json'), `${JSON.stringify(result.model, null, 2)}\n`)
  const evalOut = { ...result }
  delete evalOut.model
  writeFileSync(path.join(args['out-dir'], 'eval.json'), `${JSON.stringify(evalOut, null, 2)}\n`)
  console.log(JSON.stringify(evalOut, null, 2))
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main().catch((err) => {
    console.error(err.message || err)
    process.exit(1)
  })
}
