/**
 * Offline copy of the Core ML recipe-scorer contract.
 *
 * Field names and feature order are taken from:
 * - ios/PhotoRecipes/Services/SceneFeatures.swift
 * - ios/PhotoRecipes/Resources/recipe-scorer-v1.json (`featureOrder`)
 * - ios/PhotoRecipes/Services/AutoOptimizeController.swift (telemetry props)
 * - ios/PhotoRecipes/Features/Camera/CameraView.swift (outcome events)
 *
 * Tests re-read those sources so this file cannot silently drift.
 */

export const FEATURE_DIM = 45
export const MIN_FEATURES_V = 4
export const CAPTURE_WINDOW_SEC = 30
/** server/telemetry.ts sanitizeProps truncates ordinary string props to this length. */
export const TELEMETRY_MAX_PROP_STRING = 200
/** `feature_vector` is allowlisted above the default cap so 45-dim rows stay intact. */
export const TELEMETRY_FEATURE_VECTOR_MAX = 512

/**
 * Scorer / feature-vector recipe order. This is `SceneFeatures.recipeOrder`
 * and `BundledPresets.core` only — the ten recipes that stay 1:1 with
 * `src/data/presets.ts`. Later library packs (`BundledPresets.book`, selfie,
 * everyday, night, color looks, video) are intentionally absent: they are
 * never auto-selected and must not change FEATURE_DIM or intent one-hots.
 */
export const RECIPE_ORDER = [
  'sharp-front-to-back',
  'blur-moving-subjects',
  'panning-sharp-subject',
  'get-down-low',
  'hdr-brights-darks',
  'portrait-pop',
  'sharp-and-in-focus',
  'leading-lines',
  'minimalist-photos',
  'exposure-triangle-cheatsheet',
]

export const LIBRARY_ONLY_RECIPES = ['exposure-triangle-cheatsheet', 'get-down-low']

/** PR #199 later book pages. Library-only; not scorer candidates. */
export const BOOK_LIBRARY_RECIPES = [
  'panorama-fit-all',
  'smooth-water-reflections',
  'motion-blur-water',
  'capture-lightning',
  'shoot-sunset',
]

export const AUTO_SELECT_CANDIDATES = RECIPE_ORDER.filter(
  (id) => !LIBRARY_ONLY_RECIPES.includes(id),
)

export const SEMANTIC_GROUPS = [
  'person',
  'animal',
  'vehicle',
  'bicycleOrSport',
  'water',
  'food',
  'landscape',
  'sky',
  'sunsetOrSunrise',
  'nightOrLights',
  'architecture',
  'plantOrFlower',
  'indoor',
]

export const VECTOR_FEATURE_NAMES = [
  ...SEMANTIC_GROUPS.map((g) => `sem.${g}`),
  'subject.present',
  'subject.kind.face',
  'subject.kind.human',
  'subject.kind.animal',
  'subject.kind.salientObject',
  'subject.areaFraction',
  'subject.centerX',
  'subject.centerY',
  'motion.logSubjectSpeed',
  'motion.logBackgroundSpeed',
  'motion.logRelativeSpeed',
  'motion.panMatchesSubject',
  'motion.directionX',
  'motion.directionY',
  'light.ev100n',
  'light.highlightClip',
  'light.shadowCrush',
  'light.spreadStopsN',
  'light.subjectDeltaStopsN',
  'light.warmBias',
  'pose.elevationN',
  'pose.shakeLog',
  ...RECIPE_ORDER.map((id) => `intent.${id}`),
]

if (VECTOR_FEATURE_NAMES.length !== FEATURE_DIM) {
  throw new Error(`VECTOR_FEATURE_NAMES length ${VECTOR_FEATURE_NAMES.length} != ${FEATURE_DIM}`)
}

export const SUCCESS_EVENT = 'auto_optimize_success'

export const OUTCOME_EVENTS = [
  'optimize_photo_captured',
  'optimize_undone',
  'look_undone',
  'optimize_dial_override',
  'optimize_recipe_switched',
  'also_try_tap',
  'optimize_capture_abandoned',
]

export const PIPELINE_EVENTS = [SUCCESS_EVENT, ...OUTCOME_EVENTS, 'auto_optimize_verify']

export const CSV_COLUMNS = [
  ...Array.from({ length: FEATURE_DIM }, (_, i) => `f${i}`),
  'label',
  'weight',
]

export function featureIndex(name) {
  const i = VECTOR_FEATURE_NAMES.indexOf(name)
  if (i < 0) throw new Error(`unknown feature ${name}`)
  return i
}

export function isCandidate(recipeId) {
  return AUTO_SELECT_CANDIDATES.includes(recipeId)
}
