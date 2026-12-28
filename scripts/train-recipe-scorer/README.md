# Training the recipe scorer (offline pipeline)

This directory is the home of the **trained** Core ML recipe scorer — the
future replacement for the hand-tuned `ios/PhotoRecipes/Resources/recipe-scorer-v1.json`.
Shadow scoring is already in the app (`CoreMLRecipeScorer` beside
`JSONRecipeScorer`) and falls back to JSON when no trained
`RecipeScorer.mlmodelc` is bundled. Serving stays JSON unless the
experimental Settings toggle is on.

The scripts below turn logged Auto Optimize telemetry into a debiased,
calibrated training set. They stay offline: no iOS changes, no committed
weights.

## Model contract (must not drift)

The iOS side (`CoreMLRecipeScorer`) expects exactly this:

- **Input**: one feature per `SceneFeatures.vectorFeatureNames`, **in that
  order** (currently 45 dims). New features are appended to the end and bump
  `SceneFeatures.currentSchemaVersion`; never reorder or remove.
- **Output**: a probability distribution over the auto-select candidate
  recipe ids (all bundled recipes except `exposure-triangle-cheatsheet` and
  `get-down-low`, which are library-only and never auto-selected). Either:
  - a classifier with a `classProbability` dictionary keyed by recipe id, or
  - a single multiarray output with one element per candidate, same order as
    `SceneFeatures.autoSelectCandidates`.
- The compiled model ships in the app bundle as `RecipeScorer.mlmodelc`
  (Xcode compiles a bundled `RecipeScorer.mlmodel` automatically at build
  time). **Never commit trained weights to git** — the `.mlmodel` is a build
  input, not a source file; keep it out of the repo like any other weight
  file.

`contract.mjs` is the offline copy of that contract. `pipeline.test.mjs`
re-reads `SceneFeatures.swift` and `recipe-scorer-v1.json` so the copy
cannot silently drift.

## Training data

The training set is the telemetry the app already emits on
`auto_optimize_success`, joined to outcome events by `run_id`:

| field | meaning |
|---|---|
| `features_v` | `SceneFeatures` schema version. Rows with `features_v < 4` are dropped. |
| `feature_vector` | 45 comma-separated floats, 2-decimal quantized, in `vectorFeatureNames` order |
| `top3` | the JSON scorer's top-3 (`id:probability`) at the time — used as a prior and as the IPW propensity |
| `recipe_id` | the recipe that was applied (top-1 of the logging policy, or the staged pin) |
| `applied_recipe_id` | same as `recipe_id`; explicit applied recipe |
| `scored_recipe_id` | the scorer's top-1 at decision time (JSON or served Core ML) |
| `was_staged` | `"1"` when a staged/pinned recipe was applied instead of the scorer's pick |
| `run_id` | join key for outcome events |
| `coach_only` | `"1"` on the free-tier path (dials locked) |
| `verify_residual_ev` | closed-loop verify residual, when verify ran |
| `parent_run_id` | set on a follow-up run started from Also-try |

> **Motion features changed meaning in v4** (handheld-wobble gating: below the
> deliberate-pan threshold, `motion.logSubjectSpeed` is relative to the
> background and `motion.logBackgroundSpeed` reads as 0). The exporter drops
> `features_v < 4` rows. It does not currently recompute motion features from
> raw speed props, because those raw speeds are not on `auto_optimize_success`.

> **Ingest truncation.** Ordinary string props stay capped at 200 characters.
> `feature_vector` is allowlisted up to 512 characters on iOS `Analytics` and
> `sanitizeProps`, so a 45-dim `%.2f` vector (typically 224–269 chars) is stored
> intact. Historical rows may still be missing or 200-char truncated; the
> exporter drops those and the audit report counts them.
>
> **Staged / pinned runs.** When `was_staged=1`, `recipe_id` is the pin, not
> the scorer's choice. Training drops those rows (`staged_pinned`) and keeps
> `scored_recipe_id` on the event so the scorer's pick is still recoverable.

Outcome events on the same `run_id` (verified against the iOS emitters):

| event | emitter | props used here |
|---|---|---|
| `optimize_photo_captured` | `CameraView.playCaptureFeedback` | `run_id`, `recipe_id`, `seconds_after_ready` (≤ 30) |
| `optimize_undone` | `AutoOptimizeController.undo` | `run_id`, `recipe_id` |
| `look_undone` | `AutoOptimizeController.undo`, look chip, filter rail | `run_id`, `recipe_id`, `look_id`, `auto_applied`, `source` |
| `optimize_dial_override` | `AutoOptimizeController.recordPendingOverrideLabel` | `run_id`, `recipe_id`, `recipe_unchanged`, `exposure_delta_stops`, `ev_delta`, `shutter_delta_stops`, `iso_delta_stops`, `wb_kelvin_delta`, `hue_delta`, `saturation_delta`, `luminosity_delta` |
| `optimize_recipe_switched` | `CameraView.applyStagingIfNeeded` | `run_id`, `from_recipe_id`, `to_recipe_id`, `source` |
| `also_try_tap` | also-try chip in `CameraView` | `run_id` (parent), `recipe_id` (runner-up), `from_recipe_id` |
| `optimize_capture_abandoned` | capture-window timer | `run_id`, `recipe_id` — join-rate only |

## Weak supervision and sample weights

`weights.json` is the source of truth. Each rule has an explicit `weight`,
an `include` flag, and a note. CSV `label` is always a **winning**
auto-select recipe id.

| rule | default weight | label |
|---|---|---|
| `capture_clean` | 1.00 | applied `recipe_id` |
| `capture_after_exposure_override` | 0.55 | applied `recipe_id` |
| `capture_after_incidental_override` | 0.80 | applied `recipe_id` |
| `recipe_switched` | 0.90 | `to_recipe_id` |
| `also_try_tap` | 0.35 | runner-up `recipe_id` on the parent run |
| `undo` / `look_undo` / `abandoned` / override-without-capture | 0 (excluded) | no winner |

**Dial override is not automatically a recipe miss.** The override event
records the final dial state versus Ready. If `recipe_unchanged=1` and the
user still captures, the miss is exposure / white balance / verify — that
signal belongs to `ExposureOffsetNet`, not the recipe scorer. Those rows
stay positive for the applied recipe at the reduced
`capture_after_exposure_override` weight. Thresholds live under
`dialOverride` in `weights.json` (`exposureMissAbsStops`, `wbKelvinAbs`).
`recipe_unchanged=0` is treated as a recipe-level change.

**`also_try_tap` is weaker than a capture.** The tap means the runner-up
was worth trying, not that the user kept it. Direct capture / switch
outrank it. Priority when several outcomes share a `run_id`: undo →
recipe switch → also-try → capture (with override classification) →
override-only → abandon.

Undo, auto-applied look undo (no later capture), and abandon reject the
applied recipe but do not name a winner, so they are counted in the audit
and left out of the multinomial CSV. Loader drops iOS `build=50` /
`is_test=1` rows before join. Book / pack library recipes stay outside
`RECIPE_ORDER` and are dropped as `non_candidate_recipe`.

## Pipeline

```bash
# 0. Optional: dump telemetry JSONL (or pass --mysql with MYSQL_* env)
#    Each line: {"event","created_at","props"} or MySQL {"event","created_at","props_json"}

# 1. Audit before any training run
node scripts/train-recipe-scorer/audit.mjs --in events.jsonl

# 2. Export f0..f44,label,weight
node scripts/train-recipe-scorer/export.mjs --in events.jsonl --out /tmp/scorer/train.csv --meta /tmp/scorer/train.meta.jsonl

# 3. Train, temperature-scale, selective-prediction eval
node scripts/train-recipe-scorer/train.mjs --csv /tmp/scorer/train.csv --meta /tmp/scorer/train.meta.jsonl --out-dir /tmp/scorer

# Or run audit → export → train together
node scripts/train-recipe-scorer/pipeline.mjs --in events.jsonl --out-dir /tmp/scorer

# Unit tests (also run from npm run check)
node --test scripts/train-recipe-scorer/pipeline.test.mjs
```

`--mysql` reads `telemetry_events` for `app=photo-recipes` with the same
`MYSQL_*` env as `scripts/funnel-report.mjs`.

Converter unit tests (need numpy; coremltools for the spec check):

```bash
python3 scripts/train-recipe-scorer/export_coreml_test.py
```

### 1. Export / join

`export.mjs` joins `auto_optimize_success` to outcome events by `run_id`,
parses `feature_vector` into `f0..f44`, assigns `label` and `weight`, and
writes:

```
f0,f1,...,f44,label,weight
```

`train.meta.jsonl` keeps `run_id`, rule, IPW, and `top3` for audit/eval.
Create ML / sklearn should train on the CSV columns only.

### 2. Pre-training audit

`audit.mjs` prints (and can write) labeled row counts per recipe, outcome
join rate, class imbalance (max/min and entropy), `features_v`
distribution, drop reasons, top-1 exposure frequency, and warnings
(truncated vectors, schema drops, concentrated exposure). Run it before
every training job so a silent data cascade cannot reach the model.

### 3. Selection bias, IPW, and rare exploration

The logging policy is the on-device JSON scorer: it applies its top-1
recipe, so frequent recipes dominate the labels. The audit reports top-1
exposure frequency per auto-select recipe.

Training weights default to inverse-propensity weighting (`weights.json`
`ipw`):

- propensity = logged `top3` probability of the **applied** recipe when
  present, otherwise the empirical top-1 frequency
- `weight := rule_weight × coachOnlyMultiplier × clip(1/propensity)`
- IPW is mean-normalized to 1 so the overall loss scale stays stable

**Low-risk exploration design** (not shipped in this offline PR): keep
Also-try as the user-visible uncertainty path. For a rare controlled
trial, only when `RecipeDecider.showAlsoTry` is already true (top
probability < 0.55 or margin < 0.15), with no staged recipe and no
explicit note intent, apply the runner-up instead of top-1 with small
probability ε (start at 0.05), still offer the other recipe as Also-try,
cap at one exploration per session, and log `explored=1` plus the
propensity. Do not explore coach-only or first-run guided captures.
Until that lands, `also_try_tap` remains the only runner-up signal and
keeps its weak weight.

### 4. Confidence calibration and selective prediction

`train.mjs` fits multinomial logistic regression on the export CSV,
holds out 25% of rows, and temperature-scales on held-out NLL
(`softmax(logits / T)`). It then reports accuracy vs coverage at
max-probability thresholds around 0.5 (`0.35…0.65`). Frames below the
chosen threshold are abstentions: on device they should fall back to
`JSONRecipeScorer`, matching the Phase 4 note to fall back when max
probability is below 0.5.

`eval.json` includes uncalibrated vs calibrated NLL / accuracy / ECE,
the selective-prediction table, and JSON top-1 accuracy from logged
`top3` when meta is provided.

`train.mjs` writes `model.json` (weights + temperature), not
`RecipeScorer.mlmodel`. Convert a **real** trained `model.json` with:

```bash
python3 scripts/train-recipe-scorer/export-coreml.py \
    --model /tmp/scorer/model.json \
    --out /tmp/scorer/RecipeScorer.mlmodel
```

The converter bakes the fitted temperature into the 45→8 softmax so
on-device max probability matches the calibrated eval. Drop the file at
`ios/PhotoRecipes/Resources/RecipeScorer.mlmodel` and regenerate the
Xcode project (`cd ios && xcodegen generate`). `CoreMLRecipeScorer`
loads `RecipeScorer.mlmodelc` from the app bundle; a missing file keeps
the JSON fallback. Shadow scoring can then run beside JSON. Do not flip
the live serve toggle until shadow agreement looks acceptable.

Never commit the weights or the `.mlmodel`. Do not convert synthetic
fixtures, golden JSON-scorer scenes, or the dummy test model and ship
them as if they were trained.

### Why production telemetry cannot train this yet

Until #183, `Analytics.track` dropped any string prop longer than 200
characters, so every historical `feature_vector` was missing. Current
ingest allowlists `feature_vector` up to 512 characters. Build 91
(2026-12-23) stored the first 11 complete 45-dim vectors in production;
that is enough to smoke-test this pipeline and not enough to fit weights.
Historical rows still have no complete vectors, and `telemetry_v2` props
cannot reconstruct them. Train only after enough post-#183 labeled rows
exist **and** the capture-join hygiene bugs in
[docs/auto-optimize/build-91-telemetry.md](../../docs/auto-optimize/build-91-telemetry.md)
are fixed. Do not fill the gap with synthetic fixtures or the dummy test
model.

## Suggested Create ML path (optional)

The CSV is also a Create ML Tabular Classifier input (`label` target,
`f0..f44` features; drop or ignore `weight` if the trainer cannot use
sample weights). Prefer the Node trainer when IPW / rule weights must
be honored.

```python
from sklearn.linear_model import LogisticRegression
clf = LogisticRegression(max_iter=1000).fit(X, y, sample_weight=w)
```

Validate on-device: enable the Settings toggle, run the 8-scene manual
table, and confirm the golden fixtures still score correctly. Only then
consider flipping the default.

## Test dummy

`scripts/dev/generate-dummy-scorer-model.py` builds a random 45→5 softmax
with the MIL builder (the coremltools 9.0 sklearn converter is incompatible
with modern sklearn). It exists only so `CoreMLRecipeScorerTests` can verify
the load-and-predict plumbing. It is not a trained model and must never be
confused with one.
