import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import {
  AUTO_SELECT_CANDIDATES,
  BOOK_LIBRARY_RECIPES,
  CSV_COLUMNS,
  FEATURE_DIM,
  MIN_FEATURES_V,
  RECIPE_ORDER,
  TELEMETRY_FEATURE_VECTOR_MAX,
  TELEMETRY_MAX_PROP_STRING,
  VECTOR_FEATURE_NAMES,
} from './contract.mjs'
import { auditEvents } from './audit.mjs'
import { parseCsv, formatCsv } from './csv.mjs'
import { applyDebiasWeights, top1ExposureFrequency } from './debias.mjs'
import { exportTrainingRows } from './export.mjs'
import { isDevTelemetry, loadEventsFromText } from './io.mjs'
import { isStagedSuccess, joinSuccesses, parseFeatureVector, parseTop3 } from './join.mjs'
import { classifyDialOverride, isAutoAppliedLookUndo, labelJoinedRows, loadWeights } from './labels.mjs'
import {
  expectedCalibrationError,
  fitTemperature,
  nll,
  selectivePrediction,
  trainMultinomialLogReg,
} from './model.mjs'
import { trainAndEvaluate } from './train.mjs'
import { formatVector, syntheticJsonl, syntheticTelemetry, vectorForRecipe } from './fixtures/make-synthetic.mjs'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
const read = (p) => readFileSync(path.join(root, p), 'utf8')
const weights = loadWeights()

test('contract matches SceneFeatures.swift and recipe-scorer-v1.json', () => {
  const swift = read('ios/PhotoRecipes/Services/SceneFeatures.swift')
  const json = JSON.parse(read('ios/PhotoRecipes/Resources/recipe-scorer-v1.json'))
  assert.equal(VECTOR_FEATURE_NAMES.length, FEATURE_DIM)
  assert.deepEqual(json.featureOrder, VECTOR_FEATURE_NAMES)
  assert.match(swift, /static let currentSchemaVersion = 4/)
  assert.equal(MIN_FEATURES_V, 4)
  for (const id of RECIPE_ORDER) assert.match(swift, new RegExp(`"${id}"`))
  assert.match(swift, /\$0 != "exposure-triangle-cheatsheet" && \$0 != "get-down-low"/)
  assert.equal(AUTO_SELECT_CANDIDATES.length, 8)
  assert.ok(!AUTO_SELECT_CANDIDATES.includes('get-down-low'))
  assert.ok(!AUTO_SELECT_CANDIDATES.includes('exposure-triangle-cheatsheet'))
})

test('contract stays scoped to BundledPresets.core; PR #199 book recipes are library-only', () => {
  const bundled = read('ios/PhotoRecipes/Data/BundledPresets.swift')
  const scene = read('ios/PhotoRecipes/Models/ScenePresets.swift')
  assert.equal(RECIPE_ORDER.length, 10)
  assert.match(bundled, /static let core: \[Recipe\]/)
  assert.match(bundled, /static let book: \[Recipe\]/)
  for (const id of BOOK_LIBRARY_RECIPES) {
    assert.equal(RECIPE_ORDER.includes(id), false, id)
    assert.equal(AUTO_SELECT_CANDIDATES.includes(id), false, id)
    assert.match(bundled, new RegExp(`id: "${id}"`))
    assert.match(scene, new RegExp(`recipeId: "${id}"`))
  }
  assert.match(bundled, /`core` stays 1:1 with the web catalog and the scorer/)
})

test('telemetry event and prop names exist in the iOS emitters', () => {
  const controller = read('ios/PhotoRecipes/Services/AutoOptimizeController.swift')
  const serializer = read('ios/PhotoRecipes/Services/AOTelemetrySerializer.swift')
  const camera = read('ios/PhotoRecipes/Features/Camera/CameraView.swift')
  const telemetry = read('server/telemetry.ts')
  const analytics = read('ios/PhotoRecipes/Services/Analytics.swift')
  for (const name of [
    'auto_optimize_success',
    'optimize_undone',
    'look_undone',
    'optimize_dial_override',
    'features_v',
    'feature_vector',
    'top3',
    'run_id',
    'recipe_id',
    'exposure_delta_stops',
    'recipe_unchanged',
    'scored_recipe_id',
    'applied_recipe_id',
    'was_staged',
    'telemetryRunId',
    'joinableRunId',
  ]) {
    assert.match(controller, new RegExp(name))
  }
  assert.match(serializer, /verify_residual_ev/)
  for (const name of ['optimize_photo_captured', 'also_try_tap', 'optimize_recipe_switched', 'from_recipe_id', 'to_recipe_id', 'seconds_after_ready']) {
    assert.match(camera, new RegExp(name))
  }
  assert.match(camera, /joinableRunId/)
  assert.match(controller, /lookUndoneProps/)
  assert.match(camera, /lookUndoneProps/)
  assert.match(analytics, /featureVectorMaxPropChars = 512/)
  assert.match(analytics, /longPropKeys: Set<String> = \["feature_vector"\]/)
  assert.match(telemetry, /MAX_PROP_STRING = 200/)
  assert.match(telemetry, /MAX_FEATURE_VECTOR_STRING = 512/)
  assert.equal(TELEMETRY_MAX_PROP_STRING, 200)
  assert.equal(TELEMETRY_FEATURE_VECTOR_MAX, 512)
})

test('parseFeatureVector accepts 45 floats and flags 200-char truncation', () => {
  const full = formatVector(vectorForRecipe('portrait-pop'))
  assert.equal(full.split(',').length, 45)
  assert.ok(full.length > TELEMETRY_MAX_PROP_STRING)
  assert.ok(full.length <= TELEMETRY_FEATURE_VECTOR_MAX)
  const ok = parseFeatureVector(full)
  assert.equal(ok.ok, true)
  const truncated = parseFeatureVector(full.slice(0, TELEMETRY_MAX_PROP_STRING))
  assert.equal(truncated.ok, false)
  assert.equal(truncated.reason, 'truncated_feature_vector')
})

test('parseTop3 reads AutoOptimizeController.top3Scores format', () => {
  const top3 = parseTop3('portrait-pop:0.62,sharp-and-in-focus:0.21,leading-lines:0.09')
  assert.deepEqual(top3[0], { recipeId: 'portrait-pop', probability: 0.62 })
  assert.equal(top3.length, 3)
})

test('join drops features_v < 4, truncated vectors, library-only recipes, and staged pins', () => {
  const events = loadEventsFromText(syntheticJsonl({ perRecipe: 2 }))
  const joined = joinSuccesses(events)
  assert.ok(joined.drops.features_v_below_min >= 1)
  assert.ok(joined.drops.truncated_feature_vector >= 1)
  assert.ok(joined.drops.non_candidate_recipe >= 2)
  assert.ok(joined.drops.staged_pinned >= 1)
  assert.ok(joined.joined.every((r) => r.featuresV >= 4))
  assert.ok(joined.joined.every((r) => r.features.length === 45))
  assert.ok(joined.joined.every((r) => r.wasStaged === false))
  assert.equal(joined.joined.some((r) => r.runId === 'run-staged-hdr'), false)
})

test('staged successes keep applied vs scored recipe recoverable and stay out of training', () => {
  assert.equal(isStagedSuccess({ was_staged: '1', recipe_id: 'hdr-brights-darks' }), true)
  assert.equal(
    isStagedSuccess({
      recipe_id: 'hdr-brights-darks',
      applied_recipe_id: 'hdr-brights-darks',
      scored_recipe_id: 'portrait-pop',
    }),
    true,
  )
  assert.equal(
    isStagedSuccess({
      was_staged: '0',
      recipe_id: 'portrait-pop',
      applied_recipe_id: 'portrait-pop',
      scored_recipe_id: 'portrait-pop',
    }),
    false,
  )
  const events = loadEventsFromText(syntheticJsonl({ perRecipe: 2 }))
  const staged = events.find((e) => e.props?.run_id === 'run-staged-hdr' && e.event === 'auto_optimize_success')
  assert.equal(staged.props.recipe_id, 'hdr-brights-darks')
  assert.equal(staged.props.applied_recipe_id, 'hdr-brights-darks')
  assert.equal(staged.props.scored_recipe_id, 'portrait-pop')
  assert.equal(staged.props.was_staged, '1')
})

test('also_try_tap with an empty run_id cannot join to its parent success', () => {
  const events = loadEventsFromText(syntheticJsonl({ perRecipe: 2 }))
  const joined = joinSuccesses(events)
  const emptyTap = events.find((e) => e.event === 'also_try_tap' && e.props.run_id === '')
  assert.ok(emptyTap)
  assert.equal(
    joined.joined.some((r) => r.outcomes.alsoTry.some((tap) => tap.props.run_id === '')),
    false,
  )
  const parent = joined.joined.find((r) => r.runId === 'run-also-try-empty')
  assert.ok(parent)
  assert.equal(parent.outcomes.alsoTry.length, 0)
})

test('dial override distinguishes exposure miss from recipe change', () => {
  const row = { verifyResidualEv: 0.1 }
  const exposure = classifyDialOverride(
    { props: { recipe_unchanged: '1', exposure_delta_stops: '+0.45', ev_delta: '+0.4' } },
    row,
    weights,
  )
  assert.equal(exposure.kind, 'exposure_miss')
  const recipe = classifyDialOverride(
    { props: { recipe_unchanged: '0', exposure_delta_stops: '+0.00' } },
    row,
    weights,
  )
  assert.equal(recipe.kind, 'recipe_changed')
})

test('weak-supervision rules emit winning recipe labels and skip undo/abandon', () => {
  const events = loadEventsFromText(syntheticJsonl({ perRecipe: 6 }))
  const joined = joinSuccesses(events)
  const labeled = labelJoinedRows(joined.joined, weights)
  const byRule = Object.fromEntries(labeled.map((r) => [r.runId, r]))

  const clean = labeled.find((r) => r.rule === 'capture_clean')
  assert.ok(clean?.include)
  assert.equal(clean.label, clean.appliedRecipeId)
  assert.equal(clean.ruleWeight, weights.rules.capture_clean.weight)

  const exposure = labeled.find((r) => r.rule === 'capture_after_exposure_override')
  assert.ok(exposure?.include)
  assert.equal(exposure.label, exposure.appliedRecipeId)
  assert.ok(exposure.ruleWeight < clean.ruleWeight)

  const switched = labeled.find((r) => r.rule === 'recipe_switched' && r.include)
  assert.ok(switched)
  assert.notEqual(switched.label, switched.appliedRecipeId)

  const also = labeled.find((r) => r.rule === 'also_try_tap' && r.include)
  assert.ok(also)
  assert.equal(also.ruleWeight, weights.rules.also_try_tap.weight)
  assert.ok(also.ruleWeight < weights.rules.capture_clean.weight)

  const undo = labeled.find((r) => r.rule === 'undo')
  assert.equal(undo.include, false)

  const lookUndo = byRule['run-look-undo']
  assert.equal(lookUndo.rule, 'look_undo')
  assert.equal(lookUndo.include, false)

  const abandoned = labeled.find((r) => r.rule === 'abandoned')
  assert.equal(abandoned.include, false)

  const overrideOnly = byRule['run-override-no-capture']
  assert.equal(overrideOnly.rule, 'dial_override_only')
  assert.equal(overrideOnly.include, false)

  const late = byRule['run-late-capture']
  assert.equal(late.include, false)
})

test('export CSV has f0..f44,label,weight and audit reports imbalance + exposure', () => {
  const events = syntheticTelemetry({ perRecipe: 6 })
  const exported = exportTrainingRows(events, weights)
  const csv = formatCsv(exported.rows)
  const header = csv.trim().split('\n')[0]
  assert.equal(header, CSV_COLUMNS.join(','))
  const parsed = parseCsv(csv)
  assert.ok(parsed.length >= 8)
  assert.equal(parsed[0].features.length, 45)
  assert.ok(parsed.every((r) => AUTO_SELECT_CANDIDATES.includes(r.label)))
  assert.ok(parsed.every((r) => r.weight > 0))

  const report = auditEvents(events, weights)
  assert.ok(report.labeledRows >= 8)
  assert.ok(report.outcomeJoinRate > 0.5)
  assert.ok(report.featuresV['3'] >= 1)
  assert.ok(report.featuresV['4'] >= 1)
  assert.ok(report.drops.truncated_feature_vector >= 1)
  assert.ok(report.drops.staged_pinned >= 1)
  assert.ok(report.lookUndoJoins >= 1)
  assert.equal(joinedHasRun(events, 'run-dev-build-50'), false)
  assert.equal(joinedHasRun(events, 'run-book-library'), false)
  assert.ok(report.warnings.some((w) => w.includes('truncated feature_vector')))
  assert.ok(report.warnings.some((w) => w.includes('staged/pinned')))
  for (const id of AUTO_SELECT_CANDIDATES) {
    assert.equal(typeof report.labeledPerRecipe[id], 'number')
    assert.equal(typeof report.top1Exposure.frequency[id].share, 'number')
  }
})

test('IPW upweights rare top-1 recipes and uses logged top3 propensity', () => {
  const joined = [
    { recipeId: 'portrait-pop', appliedRecipeId: 'portrait-pop', top3: [{ recipeId: 'portrait-pop', probability: 0.8 }] },
    { recipeId: 'portrait-pop', appliedRecipeId: 'portrait-pop', top3: [{ recipeId: 'portrait-pop', probability: 0.8 }] },
    { recipeId: 'portrait-pop', appliedRecipeId: 'portrait-pop', top3: [{ recipeId: 'portrait-pop', probability: 0.8 }] },
    { recipeId: 'leading-lines', appliedRecipeId: 'leading-lines', top3: [{ recipeId: 'leading-lines', probability: 0.2 }] },
  ]
  const exposure = top1ExposureFrequency(joined)
  assert.equal(exposure.counts['portrait-pop'], 3)
  assert.equal(exposure.counts['leading-lines'], 1)

  const labeled = joined.map((row, i) => ({
    ...row,
    include: true,
    label: row.recipeId,
    ruleWeight: 1,
    weight: 1,
    coachOnly: false,
    runId: `r${i}`,
  }))
  const { rows } = applyDebiasWeights(labeled, joined, {
    ...weights,
    ipw: { ...weights.ipw, enabled: true, normalizeMeanToOne: false },
  })
  const common = rows.find((r) => r.appliedRecipeId === 'portrait-pop')
  const rare = rows.find((r) => r.appliedRecipeId === 'leading-lines')
  assert.equal(common.propensitySource, 'logged_top3')
  assert.ok(rare.ipw > common.ipw)
})

test('temperature scaling lowers held-out NLL versus a too-sharp temperature', () => {
  const rows = []
  for (const recipeId of AUTO_SELECT_CANDIDATES) {
    for (let i = 0; i < 12; i++) {
      // 20% label noise so the MAP class is not always correct — otherwise a
      // perfectly sharp softmax is already NLL-optimal and T→0.
      const noisy =
        i % 5 === 0
          ? AUTO_SELECT_CANDIDATES[(AUTO_SELECT_CANDIDATES.indexOf(recipeId) + 1) % AUTO_SELECT_CANDIDATES.length]
          : recipeId
      rows.push({
        features: vectorForRecipe(recipeId, (i - 6) * 0.03),
        label: noisy,
        weight: 1,
      })
    }
  }
  const model = trainMultinomialLogReg(rows, { epochs: 220, seed: 3 })
  const sharpNll = nll(model, rows, 0.2)
  const sharpEce = expectedCalibrationError(model, rows, 0.2)
  const fit = fitTemperature(model, rows)
  assert.ok(fit.temperature > 0.2)
  assert.ok(fit.nll <= nll(model, rows, 1) + 1e-9)
  assert.ok(fit.nll < sharpNll)
  assert.ok(expectedCalibrationError(model, rows, fit.temperature) <= sharpEce + 1e-9)
})

test('selective prediction reports accuracy vs coverage around 0.5 fallback', () => {
  const events = syntheticTelemetry({ perRecipe: 12 })
  const exported = exportTrainingRows(events, { ...weights, ipw: { ...weights.ipw, enabled: false } })
  const rows = exported.included.map((r) => ({ features: r.features, label: r.label, weight: r.weight }))
  const result = trainAndEvaluate(rows, {
    meta: exported.included.map((r) => ({ run_id: r.runId, label: r.label, top3: r.top3 })),
  })
  assert.ok(result.calibrated.temperature > 0)
  assert.ok(result.selective.some((r) => r.threshold === 0.5))
  const half = result.selective.find((r) => r.threshold === 0.5)
  assert.ok(half.coverage >= 0 && half.coverage <= 1)
  assert.equal(half.fallback, 'JSONRecipeScorer')
  const model = result.model
  const table = selectivePrediction(model, rows, { temperature: model.temperature })
  for (let i = 1; i < table.length; i++) {
    assert.ok(table[i].coverage <= table[i - 1].coverage + 1e-9)
  }
})

test('a complete 45-dim %.2f feature_vector exceeds the ordinary 200-char cap and fits the 512 allowlist', () => {
  const shortest = Array.from({ length: FEATURE_DIM }, () => '0.00').join(',')
  assert.equal(shortest.length, 224)
  assert.ok(shortest.length > TELEMETRY_MAX_PROP_STRING)
  assert.ok(shortest.length <= TELEMETRY_FEATURE_VECTOR_MAX)
  const parsed = parseFeatureVector(shortest)
  assert.equal(parsed.ok, true)
})

test('dummy Core ML weights stay in the test bundle; the app loads RecipeScorer.mlmodelc', () => {
  const appTree = path.join(root, 'ios/PhotoRecipes')
  const walk = (dir, acc = []) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const p = path.join(dir, entry.name)
      if (entry.isDirectory()) walk(p, acc)
      else acc.push(p)
    }
    return acc
  }
  const appModels = walk(appTree).filter((p) => p.endsWith('.mlmodel') || p.endsWith('.mlmodelc'))
  assert.deepEqual(appModels, [], 'do not ship DummyScorer or an untrained RecipeScorer in the app target')
  assert.ok(readFileSync(path.join(root, 'ios/PhotoRecipesTests/Resources/DummyScorer.mlmodel')).length > 0)
  const coreml = read('ios/PhotoRecipes/Services/CoreMLRecipeScorer.swift')
  assert.match(coreml, /forResource: "RecipeScorer", withExtension: "mlmodelc"/)
  const project = read('ios/project.yml')
  assert.match(project, /path: PhotoRecipes/)
  assert.match(coreml, /UserDefaults.standard.bool\(forKey: useCoreMLDefaultsKey\)/)
})

function joinedHasRun(events, runId) {
  return joinSuccesses(events).joined.some((r) => r.runId === runId)
}

test('look_undone joins by run_id and auto-applied undos are labeled look_undo', () => {
  const events = loadEventsFromText(syntheticJsonl({ perRecipe: 2 }))
  const joined = joinSuccesses(events)
  const row = joined.joined.find((r) => r.runId === 'run-look-undo')
  assert.ok(row)
  assert.equal(row.outcomes.lookUndone.length, 1)
  assert.equal(row.outcomes.lookUndone[0].props.recipe_id, 'portrait-pop')
  assert.equal(isAutoAppliedLookUndo(row.outcomes.lookUndone[0]), true)
  const labeled = labelJoinedRows(joined.joined, weights)
  assert.equal(labeled.find((r) => r.runId === 'run-look-undo')?.rule, 'look_undo')
})

test('loader drops iOS build-50 / is_test telemetry before join', () => {
  assert.equal(isDevTelemetry({ build: '50' }), true)
  assert.equal(isDevTelemetry({ is_test: '1' }), true)
  assert.equal(isDevTelemetry({ build: '201' }), false)
  const events = loadEventsFromText(syntheticJsonl({ perRecipe: 2 }))
  assert.equal(events.some((e) => e.props?.run_id === 'run-dev-build-50'), false)
})

test('JSONL loader accepts MySQL-shaped props_json rows', () => {
  const events = loadEventsFromText(
    JSON.stringify({
      event: 'auto_optimize_success',
      created_at: '2026-12-01T00:00:00.000Z',
      props_json: JSON.stringify({
        run_id: 'abc',
        recipe_id: 'portrait-pop',
        features_v: '4',
        feature_vector: formatVector(vectorForRecipe('portrait-pop')),
        top3: 'portrait-pop:0.70,sharp-and-in-focus:0.20,leading-lines:0.05',
      }),
    }),
  )
  assert.equal(events[0].props.run_id, 'abc')
  const joined = joinSuccesses(events)
  assert.equal(joined.joined.length, 1)
})
