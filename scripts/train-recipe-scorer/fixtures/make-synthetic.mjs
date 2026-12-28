/**
 * Build synthetic telemetry fixtures for unit tests and local dry-runs.
 * Feature vectors are full 45-dim (not ingest-truncated) so training can run.
 */
import { AUTO_SELECT_CANDIDATES, FEATURE_DIM, featureIndex } from '../contract.mjs'

function blank() {
  return Array(FEATURE_DIM).fill(0)
}

export function vectorForRecipe(recipeId, jitter = 0) {
  const v = blank()
  const set = (name, value) => {
    v[featureIndex(name)] = value
  }
  set('subject.present', 1)
  set('subject.centerX', 0.5)
  set('subject.centerY', 0.48)
  set('light.ev100n', 0.55)
  set('pose.elevationN', 0.5)
  switch (recipeId) {
    case 'portrait-pop':
      set('sem.person', 0.92)
      set('subject.kind.face', 1)
      set('subject.areaFraction', 0.28)
      set('light.subjectDeltaStopsN', 0.4)
      break
    case 'blur-moving-subjects':
      set('sem.water', 0.88)
      set('motion.logSubjectSpeed', 0.86)
      set('motion.logRelativeSpeed', 0.8)
      set('subject.kind.salientObject', 1)
      set('subject.areaFraction', 0.2)
      break
    case 'panning-sharp-subject':
      set('sem.vehicle', 0.9)
      set('sem.bicycleOrSport', 0.7)
      set('motion.logSubjectSpeed', 0.8)
      set('motion.logBackgroundSpeed', 0.78)
      set('motion.panMatchesSubject', 1)
      set('subject.kind.salientObject', 1)
      break
    case 'hdr-brights-darks':
      set('sem.sky', 0.7)
      set('light.highlightClip', 0.82)
      set('light.shadowCrush', 0.74)
      set('light.spreadStopsN', 0.88)
      set('subject.areaFraction', 0.12)
      break
    case 'leading-lines':
      set('sem.architecture', 0.93)
      set('subject.present', 0)
      set('subject.areaFraction', 0.04)
      break
    case 'minimalist-photos':
      set('sem.sky', 0.9)
      set('subject.present', 0)
      set('subject.areaFraction', 0.02)
      set('light.spreadStopsN', 0.2)
      break
    case 'sharp-front-to-back':
      set('sem.landscape', 0.94)
      set('sem.sky', 0.6)
      set('subject.areaFraction', 0.08)
      set('light.ev100n', 0.7)
      break
    case 'sharp-and-in-focus':
    default:
      set('sem.food', 0.55)
      set('subject.kind.salientObject', 1)
      set('subject.areaFraction', 0.33)
      set('motion.logSubjectSpeed', 0.1)
      break
  }
  if (jitter) {
    for (let i = 0; i < v.length; i++) v[i] = Math.min(1, Math.max(-1, v[i] + jitter * (((i * 17) % 10) / 50 - 0.1)))
  }
  return v
}

export function formatVector(values) {
  return values.map((x) => Number(x).toFixed(2)).join(',')
}

function ev(event, t, props) {
  return { event, created_at: new Date(t).toISOString(), props }
}

export function syntheticTelemetry({ perRecipe = 12, seedJitter = true } = {}) {
  const events = []
  let t = Date.parse('2026-12-01T00:00:00Z')
  let n = 0
  const recipes = AUTO_SELECT_CANDIDATES

  const pushSuccess = (runId, recipeId, extra = {}) => {
    const sceneId = extra.sceneId || recipeId
    const features = vectorForRecipe(sceneId, seedJitter ? ((n % 5) - 2) * 0.01 : 0)
    const runner = extra.runner || recipes[(recipes.indexOf(recipeId) + 1) % recipes.length]
    events.push(
      ev('auto_optimize_success', t, {
        recipe_id: recipeId,
        run_id: runId,
        parent_run_id: extra.parent_run_id || '',
        features_v: extra.features_v ?? '4',
        feature_vector: extra.feature_vector ?? formatVector(features),
        top3: extra.top3 ?? `${recipeId}:0.62,${runner}:0.21,${recipes[(recipes.indexOf(recipeId) + 2) % recipes.length]}:0.09`,
        trigger: extra.trigger || 'manual',
        coach_only: extra.coach_only || '0',
        verify_residual_ev: extra.verify_residual_ev ?? '0.05',
        telemetry_v2: '1',
        was_staged: extra.was_staged || '0',
        applied_recipe_id: extra.applied_recipe_id || recipeId,
        scored_recipe_id: extra.scored_recipe_id || recipeId,
        ...(extra.build ? { build: extra.build } : {}),
        ...(extra.app_version ? { app_version: extra.app_version } : {}),
        ...(extra.is_test ? { is_test: extra.is_test } : {}),
      }),
    )
  }

  for (const recipeId of recipes) {
    for (let i = 0; i < perRecipe; i++) {
      n++
      t += 60_000
      const runId = `run-${recipeId}-${i}`
      const mode = i % 6
      const runner = recipes[(recipes.indexOf(recipeId) + 1) % recipes.length]
      // Switch / also-try scenes look like the recipe the user actually wanted.
      const sceneId = mode === 3 || mode === 4 ? runner : recipeId
      pushSuccess(runId, recipeId, {
        sceneId,
        runner,
        top3:
          mode === 3 || mode === 4
            ? `${recipeId}:0.41,${runner}:0.33,${recipes[(recipes.indexOf(recipeId) + 2) % recipes.length]}:0.12`
            : undefined,
      })
      if (mode === 0) {
        events.push(ev('optimize_photo_captured', t + 4000, { recipe_id: recipeId, run_id: runId, seconds_after_ready: '4' }))
      } else if (mode === 1) {
        events.push(
          ev('optimize_dial_override', t + 3500, {
            recipe_id: recipeId,
            run_id: runId,
            recipe_unchanged: '1',
            exposure_delta_stops: '+0.45',
            ev_delta: '+0.5',
            shutter_delta_stops: '+0.40',
            iso_delta_stops: '+0.00',
            wb_kelvin_delta: '+0',
          }),
        )
        events.push(ev('optimize_photo_captured', t + 5000, { recipe_id: recipeId, run_id: runId, seconds_after_ready: '5' }))
      } else if (mode === 2) {
        events.push(ev('optimize_undone', t + 2000, { recipe_id: recipeId, run_id: runId, trigger: 'manual', had_look: '0' }))
      } else if (mode === 3) {
        const to = recipes[(recipes.indexOf(recipeId) + 1) % recipes.length]
        events.push(
          ev('optimize_recipe_switched', t + 2500, {
            from_recipe_id: recipeId,
            to_recipe_id: to,
            source: 'library',
            run_id: runId,
          }),
        )
      } else if (mode === 4) {
        const runner = recipes[(recipes.indexOf(recipeId) + 1) % recipes.length]
        events.push(
          ev('also_try_tap', t + 1800, {
            recipe_id: runner,
            from_recipe_id: recipeId,
            run_id: runId,
          }),
        )
      } else {
        events.push(ev('optimize_capture_abandoned', t + 31_000, { recipe_id: recipeId, run_id: runId, trigger: 'manual' }))
      }
    }
  }

  // Schema / quality edge cases
  t += 60_000
  pushSuccess('run-old-schema', 'portrait-pop', { features_v: '3' })
  events.push(ev('optimize_photo_captured', t + 1000, { recipe_id: 'portrait-pop', run_id: 'run-old-schema', seconds_after_ready: '1' }))

  t += 60_000
  const full = formatVector(vectorForRecipe('portrait-pop'))
  pushSuccess('run-truncated', 'portrait-pop', { feature_vector: full.slice(0, 200) })
  events.push(ev('optimize_photo_captured', t + 1000, { recipe_id: 'portrait-pop', run_id: 'run-truncated', seconds_after_ready: '1' }))

  t += 60_000
  pushSuccess('run-library-only', 'get-down-low')
  events.push(ev('optimize_photo_captured', t + 1000, { recipe_id: 'get-down-low', run_id: 'run-library-only', seconds_after_ready: '1' }))

  t += 60_000
  pushSuccess('run-override-no-capture', 'hdr-brights-darks')
  events.push(
    ev('optimize_dial_override', t + 3000, {
      recipe_id: 'hdr-brights-darks',
      run_id: 'run-override-no-capture',
      recipe_unchanged: '1',
      exposure_delta_stops: '+0.80',
      ev_delta: '+0.8',
    }),
  )

  t += 60_000
  pushSuccess('run-late-capture', 'leading-lines')
  events.push(ev('optimize_photo_captured', t + 40_000, { recipe_id: 'leading-lines', run_id: 'run-late-capture', seconds_after_ready: '40' }))

  t += 60_000
  pushSuccess('run-staged-hdr', 'hdr-brights-darks', {
    was_staged: '1',
    applied_recipe_id: 'hdr-brights-darks',
    scored_recipe_id: 'portrait-pop',
    top3: 'portrait-pop:0.62,sharp-and-in-focus:0.21,leading-lines:0.09',
    sceneId: 'portrait-pop',
  })
  events.push(ev('optimize_photo_captured', t + 1000, { recipe_id: 'hdr-brights-darks', run_id: 'run-staged-hdr', seconds_after_ready: '1' }))

  t += 60_000
  pushSuccess('run-also-try-empty', 'portrait-pop')
  events.push(ev('also_try_tap', t + 1800, { recipe_id: 'sharp-and-in-focus', from_recipe_id: 'portrait-pop', run_id: '' }))

  t += 60_000
  pushSuccess('run-look-undo', 'portrait-pop')
  events.push(
    ev('look_undone', t + 1500, {
      look_id: 'warmGlow',
      recipe_id: 'portrait-pop',
      run_id: 'run-look-undo',
      auto_applied: '1',
      source: 'chip',
    }),
  )

  t += 60_000
  pushSuccess('run-book-library', 'panorama-fit-all')
  events.push(ev('optimize_photo_captured', t + 1000, { recipe_id: 'panorama-fit-all', run_id: 'run-book-library', seconds_after_ready: '1' }))

  t += 60_000
  pushSuccess('run-dev-build-50', 'portrait-pop', { build: '50', app_version: '2.0' })
  events.push(ev('optimize_photo_captured', t + 1000, { recipe_id: 'portrait-pop', run_id: 'run-dev-build-50', seconds_after_ready: '1', build: '50' }))

  return events
}

export function syntheticJsonl(opts) {
  return syntheticTelemetry(opts).map((e) => JSON.stringify(e)).join('\n') + '\n'
}
