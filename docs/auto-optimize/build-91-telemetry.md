# Build 91 Auto Optimize telemetry — first production feature vectors

Date of capture: 2026-12-23. Device: Yisheng's iPhone (`anon_id` `D12B7EF9-…`, `iPhone17,5`). Marketing version 1.10. Source export: production `telemetry_events` for this device from 15:50:36–22:27:53 UTC (8:50:36 AM–3:27:53 PM MST). 330 rows: 115 from build 90, 215 from build 91.

Build 91 was cut from `main` at `67e35e0`, after PR #182 (Also-try one-shot unpin) and PR #183 (`feature_vector` allowlisted to 512 chars). PR #184 (Core ML drop-in) landed later the same day, so every build 91 `recipe_scorer_shadow` row is `shadow_ran=0`, `shadow_fallback=no_model`, `served_scorer=json`.

This note is the first-look analysis of that export, with root causes checked against the iOS and training code on current `main`. Related: [telemetry.md](../telemetry.md), [perception-pipeline.md](./perception-pipeline.md), [train-recipe-scorer/README.md](../../scripts/train-recipe-scorer/README.md).

Times below are UTC, with MST (UTC−7) in parentheses where a clock time helps.

---

## 1. What build 91 proved

Build 91 session `9DAC9509-B832-427C-AD12-8A512EFC1E5E` ran from 21:09:59–22:27:53 UTC (2:09:59–3:27:53 PM MST): 11 `auto_optimize_start` / `auto_optimize_success` pairs, 11 `auto_optimize_verify` rows, 10 `capture_after_optimize` rows, 0 `also_try_tap`, 0 `optimize_dial_override`, 0 `optimize_undone`, 0 `look_undone`.

### 1.1 Feature vectors are finally stored

Every build 91 success carries a 45-dim `feature_vector`:

| run | chars | non-zero dims | value range |
|---|---|---|---|
| `DCDC8520` | 225 | 11 | [−0.12, 1.00] |
| `ABA805F5` | 228 | 17 | [−0.79, 1.00] |
| `EB8E9820` | 227 | 18 | [−0.82, 1.00] |
| `2155F30C` | 225 | 11 | [−0.12, 1.00] |
| `6EF4FFF1` | 227 | 17 | [−0.15, 1.00] |
| `F7D35FD6` | 228 | 16 | [−1.00, 1.00] |
| `59A5CB90` | 229 | 17 | [−0.62, 1.00] |
| `0C9B2FD1` | 228 | 16 | [−0.25, 1.00] |
| `4B556F7A` | 230 | 17 | [−1.00, 1.00] |
| `98DD0628` | 229 | 16 | [−0.61, 1.00] |
| `0A14060E` | 226 | 13 | [−0.30, 1.00] |

All 11 have `features_v=4`, `telemetry_v2=1`, `gpu_stats=metal`, `thermal_state=nominal`. `gpu_clip` is in [0.000, 0.020]; `gpu_crush` is in [0.000, 0.016]. Intent dims (the last 10 of `SceneFeatures.vectorFeatureNames`) are all 0.00 — no typed scene note.

Build 90 in this same export stored **0** `feature_vector` keys on 6 successes. That matches the pre-#183 200-char drop in `Analytics.sanitizeProps`.

### 1.2 Scoring is unpinned and matches the JSON scorer

All 11 build 91 successes: `was_staged=0`, empty `pin_reason` / `pin_recipe_id`, `applied_recipe_id == scored_recipe_id`.

| applied recipe | runs |
|---|---|
| `sharp-front-to-back` | 4 |
| `panning-sharp-subject` | 4 |
| `portrait-pop` | 3 |
| `hdr-brights-darks` | 0 |
| `sharp-and-in-focus` | 0 |
| `leading-lines` | 0 |
| `blur-moving-subjects` | 0 |
| `minimalist-photos` | 0 |

Also-try chip shown on 5/11 (`RecipeDecider`: top p < 0.55 or margin < 0.15). Closest calls: `ABA805F5` top_p 0.23 / margin 0.03, `DCDC8520` 0.30 / 0.07. HDR appeared as runner-up on 3 runs and was never applied. Also-try was never tapped, so the one-shot unpin from PR #182 is still unexercised in production.

Build 90 in this export: 3/6 successes were `was_staged=1` applying `hdr-brights-darks` while `top3` still ranked `panning-sharp-subject` first, and verify was `skipped` on those three. That is the Also-try pin bug #182 fixed. The other 3 build 90 successes applied `panning-sharp-subject` with `was_staged=0`. Build 90 successes in this file also lack `scored_recipe_id` / `pin_*` (those fields shipped with the later telemetry work).

### 1.3 Verify loop ran on every build 91 success

`ExposureVerifyLoop.convergenceToleranceEV` is 0.3. All 11 build 91 verifies report `verify_status=converged`, residual in [−0.03, +0.16] EV, 0–2 iterations:

| run | initial error | residual | iterations | corrections |
|---|---|---|---|---|
| `DCDC8520` | −0.02 | −0.02 | 0 | — |
| `ABA805F5` | −0.03 | −0.03 | 0 | — |
| `EB8E9820` | +0.07 | +0.07 | 0 | — |
| `2155F30C` | +0.34 | −0.03 | 1 | shutter ×1 |
| `6EF4FFF1` | +0.10 | +0.10 | 0 | — |
| `F7D35FD6` | +0.08 | +0.08 | 0 | — |
| `59A5CB90` | −0.69 | +0.13 | 1 | ISO ×1 |
| `0C9B2FD1` | −0.34 | +0.16 | 2 | ISO ×2 |
| `4B556F7A` | +0.08 | +0.08 | 0 | — |
| `98DD0628` | +0.08 | +0.08 | 0 | — |
| `0A14060E` | −0.02 | −0.02 | 0 | — |

8/11 needed no correction. The three that iterated started outside the 0.3 EV deadband and finished inside it. `plan_residual_ev` is `0.00` on every success — the planner thought it hit the target; the meter disagreed on those three.

In this export, build 90 verify ran on 3/6 successes (the unstaged panning runs). Day-level production context outside this file: 3/33 verify events on build 90 that morning.

### 1.4 Latency

`auto_optimize_success.latency_ms` on build 91: 12312, 1058, 1049, 821, 641, 1146, 1513, 1498, 727, 484, 431.

- First run `DCDC8520`: **12,312 ms**, of which `stage_inference_ms=12004`. AE was 5 ms.
- Remaining 10: median **935 ms**, range 431–1,513 ms. (1,049 ms is the median of all 11, pulled up by the cold-start run.)
- After the first run, `stage_inference_ms` is 63–113 ms.

AE timeouts (`CameraSession.convergeAutoExposure` default 600 ms) fired on 4/11 runs (36%), with `stage_aeConvergence_ms` 615–652. All four still succeeded. `optimize_fallback.reason=ae_converge_timeout`. `was_lens_switching=unknown` on every timeout row, matching `AEDiagnostics.timeoutProps` when no lens-switch signal exists.

### 1.5 Looks and subject-change

Auto looks applied on 6/11 runs (`source=auto`): `crispCool` ×3, `warmGlow` ×3. No `look_undone`. Two `trigger=subject_change` re-runs (`0C9B2FD1` portrait-pop, `4B556F7A` panning). Two `ao_subject_change_skipped` with `reason=cooldown` (`AutoOptimizeController.subjectChangeCooldown` = 10 s). Subject-change re-run requires a *different* top recipe with p ≥ 0.55 (`subjectChangeMinProbability`).

### 1.6 What `audit.mjs` does with this export

Running `node scripts/train-recipe-scorer/audit.mjs` on the 330-row dump:

- 17 successes, 11 usable (schema + vector)
- drops: `staged_pinned` 3 (build 90 HDR pins), `missing_feature_vector` 3 (build 90 unstaged)
- outcome join rate 9/11
- **9 labeled rows, all `capture_clean`**: `sharp-front-to-back` 4, `panning-sharp-subject` 3, `portrait-pop` 2
- unlabeled: `0C9B2FD1`, `4B556F7A` (superseded before shutter)
- warning: at least one auto-select recipe has zero labeled rows; top-1 share 36.4%

Of those 9 labels, one is poisoned: `98DD0628`, whose capture `run_id` / recipe belong to a different photo. `139CFDD8` has no `auto_optimize_success` row, so `join.mjs` never turns it into a label; it is a lost example, not a bad one. The current labeler reads `optimize_photo_captured` and ignores `capture_after_optimize.classification`.

---

## 2. Code-verified telemetry bugs

### 2.1 `afterManualOverride` on 8/10 captures, with 0 dial-override events

Build 91 `capture_after_optimize`:

| run | classification | `seconds_after_ready` |
|---|---|---|
| `DCDC8520` | `afterComplete` | 14 |
| `ABA805F5` | `afterComplete` | 3 |
| `EB8E9820` | `afterManualOverride` | 3 |
| `2155F30C` | `afterManualOverride` | 3 |
| `6EF4FFF1` | `afterManualOverride` | 3 |
| `F7D35FD6` | `afterManualOverride` | 3 |
| `139CFDD8` | `afterManualOverride` | 8 |
| `59A5CB90` | `afterManualOverride` | 4 |
| `98DD0628` | `afterManualOverride` | 0 |
| `0A14060E` | `afterManualOverride` | 4 |

The first two captures of the session are `afterComplete`. Every later capture is `afterManualOverride`. There is a 39-minute event gap between 21:10:53 and 21:50:04 UTC (2:10–2:50 PM MST) with no telemetry at all.

**Root cause.** Production classification reads `optimizer.isDirtyOverride` in `CameraView.playCaptureFeedback` (the unit-tested `OptimizeAttribution.classifyCapture` path is unused at emit time):

```swift
"classification": optimizer.isDirtyOverride ? "afterManualOverride" : "afterComplete"
```

`isDirtyOverride` is set only by `AutoOptimizeController.markDirty`. Call sites: dial sheets, `ControlsSheet` "Reset to Auto", filter-rail look apply, named-look apply. Auto look apply (`LookSuggester`, `source=auto`) leaves the flag unchanged, which is why the first two captures stayed `afterComplete` even though `DCDC8520` auto-applied `crispCool`.

`isDirtyOverride` is cleared in `resetToAgent` and `clear()`. `run()` leaves the flag as-is. Once any `markDirty` fires, every later capture in the process is `afterManualOverride` until undo / camera reset.

`markDirty` arms `optimize_dial_override` only when `lastRunId` is still set. Capture consumes `lastRunId` in `takeRecentRunIdForCapture`. A dial / look / Reset-to-Auto touch *after* a capture therefore:

1. sets `isDirtyOverride = true`
2. emits **no** `optimize_dial_override` (`lastRunId` is nil)
3. leaves the flag stuck for every subsequent run

That matches this export: 0 `optimize_dial_override` rows, sticky `afterManualOverride` after the silent 39-minute gap. Verify ISO/shutter writes and `camera_exposure_reset` leave `isDirtyOverride` unchanged.

**Impact.**

- Training today: `scripts/train-recipe-scorer/join.mjs` indexes `optimize_photo_captured`. `labels.mjs` therefore still tagged 9 rows `capture_clean`. The inflated classification currently leaves training rows in place. Filtering on `afterComplete` later would drop 8 of these 10 captures.
- Admin KPI today: `server/adminAnalytics.ts` `correlatedCaptureRuns` counts a run only when `classification=afterComplete`. On this session that KPI would score 2/11 successes as captured, even though 10 optimize-linked captures happened and 9 of those `capture_success` rows have `optimized=1`.
- Capture-ready funnel in [admin-analytics.md](../admin-analytics.md) has the same `afterComplete` gate.

**Fix.** Reset `isDirtyOverride` at the start of every `run()`. Classify with `OptimizeAttribution` (already unit-tested) or at least snapshot dirtiness for *this* run. Emit a `markDirty` breadcrumb with `run_id` (empty when outside a live run) so a stuck flag is visible. Until that ships, weekly reports must not treat `afterManualOverride` as a user correction.

### 2.2 Lost run `139CFDD8` — capture without start/success

At 22:07:47 UTC (3:07:47 PM MST):

- `shutter_tap`
- `capture_ready_shutter_tap` `run_id=139CFDD8-16C8-4B2A-98C9-E9F2EA44E8F8`
- `optimize_photo_captured` recipe `panning-sharp-subject`, `seconds_after_ready=8`
- `capture_after_optimize` `afterManualOverride`
- `capture_success` `optimized=1`

No `auto_optimize_start`, `auto_optimize_success`, `auto_optimize_verify`, `recipe_scorer_shadow`, `optimize_latency_summary`, `optimize_stage_complete`, or `capture_ready_view` exists for `139CFDD8` anywhere in the export. Previous stored event: 22:02:09 UTC (`F7D35FD6` capture). Next: 22:07:49 UTC (`59A5CB90` start).

`lastRunDate` is assigned at **run start** (`AutoOptimizeController.run`, and the test seam). `seconds_after_ready=8` therefore places the missing start near 22:07:39 UTC. The Ready burst (~10 POSTs) never landed. Capture-side POSTs 8 seconds later did.

**Root cause.** `Analytics.track` is fire-and-forget: one `Task` per event, `APIClient.postTelemetry`, catch-and-drop. No disk queue, no retry, no batch, no background flush. Production failures are silent (`#if DEBUG` print only). A short network blip or a suspend during the Ready burst drops the whole run identity; later events succeed independently.

`capture_ready_shutter_tap` proves the run completed on device: that event fires only when `captureReadiness.isOptimizedCaptureReady`, which requires `optimizer.lastRunId != nil`.

**Impact on training.** `join.mjs` starts from `auto_optimize_success`. The `139CFDD8` capture is invisible to labels. The feature vector for that scene is gone. Join rate looks healthier than collection actually was (the audit's 9/11 uses stored successes as the denominator).

**Fix.** Persist an outbound telemetry queue (at least for `auto_optimize_*`, `optimize_photo_captured`, `capture_after_optimize`) and flush on foreground. Add a weekly integrity check: every `optimize_photo_captured.run_id` must have a matching `auto_optimize_success`.

### 2.3 Run-attribution race: shutter on `4B556F7A`, capture logged as `98DD0628`

22:08:16.732 UTC — `4B556F7A` success, `panning-sharp-subject`.  
22:08:17.039 — `shutter_tap` + `capture_ready_shutter_tap` **`run_id=4B556F7A`**.  
22:08:18.078 — `ao_tap` + `auto_optimize_start` **`98DD0628`**.  
22:08:18.560 — `optimize_photo_captured` **`run_id=98DD0628`**, `recipe_id=panning-sharp-subject`, `seconds_after_ready=0`.  
22:08:18.560 — `capture_after_optimize` on `98DD0628`.  
22:08:18.601 — `98DD0628` success, `portrait-pop`.  
22:08:18.633 — `capture_success` `optimized=0`.  
No `capture_ready_view` for `98DD0628`.

**Root cause.** `takePhoto` records the shutter-tap run id correctly (`optimizer.lastRunId` at tap = `4B556F7A`). `session.capturePhoto()` is async. During that wait the user tapped AO; `run()` immediately overwrote `lastRunId` / `lastRunDate` with `98DD0628`. `playCaptureFeedback` then called `takeRecentRunIdForCapture()`, which reads **current** `lastRunId`, so the completed photo was attributed to the in-flight run. `recipe_id` came from `chosenRecipeId`, still `panning-sharp-subject` because `98DD0628` had not applied yet. `seconds_after_ready=0` because `lastRunDate` had just been reset at the new run's start. `capture_success.optimized` is `optimizer.phase == .ready`, which was false while `98DD0628` was still sensing. `capture_ready_view` requires `optimizer.lastRunId` at Ready; the racing capture had already consumed it.

The shutter stays enabled during `.optimizing` (`CaptureReadiness.shutterEnabled`). AO during an in-flight capture is allowed. Attribution is bound at completion, not at tap.

**Impact on training.** `audit.mjs` labeled `98DD0628` as `capture_clean` for **`portrait-pop`**, because `labels.mjs` takes `recipe_id` from the success row and treats any `optimize_photo_captured` on that `run_id` as a keep. The photo was taken under `4B556F7A` / `panning-sharp-subject`. `4B556F7A` itself is `unlabeled` (no capture on its id). One race produced a false portrait positive and a missing panning positive.

**Fix.** Snapshot `runId`, `recipeId`, `isDirtyOverride`, and ready timestamp at shutter tap; pass that snapshot into `playCaptureFeedback`. Keep a new `run()` from stealing an in-flight capture's id. Gate `capture_ready_view` on the completing run id.

### 2.4 12-second cold-start inference

`DCDC8520` is the first AO of the build 91 process (session_start 21:09:59, first shutter unoptimized, AO at 21:10:03). `optimize_latency_summary.stage_inference_ms=12004` of `total_ms=12312`. The next run, 34 seconds later, reports `stage_inference_ms=92`.

The inference stage is AE-done → scored features. On a cold `SceneSensor`, `current()` has `slowFeatures == nil`, so `age` is infinite and `AutoOptimizeController` calls `refreshNow`: one Vision classification + subject + flow pass plus `GPUStatsEngine` Metal. There is no prewarm symbol in the iOS tree. `SceneSensor.start()` only kicks the 1 Hz loop; the first tap still pays compile / first-prediction cost. Later runs reuse a warm snapshot unless `age > 1` or the frame predates AE convergence.

`seconds_after_ready=14` on the first capture is consistent with `lastRunDate` being start time: 12.3 s of optimize + ~2 s of framing. Admin analytics currently treats `seconds_after_ready` as ready-to-shutter.

**Fix.** Prewarm Vision + Metal (and Core ML once a model ships) on `camera_open` / first frame. Record `cold_start=1` when `stage_inference_ms` exceeds a warm budget so p95 latency is not dominated by process-first runs. Set `lastRunDate` at Ready, or rename the prop.

### 2.5 36% AE converge timeout

`convergeAutoExposure` waits up to 600 ms for `!isAdjustingExposure && abs(exposureTargetOffset) < 0.15`. Timeout proceeds anyway and logs `ae_converge_timeout`. Build 91: 4/11. Timeout stage times 615–652 ms. Non-timeout AE times: 5, 6, 6, 8, 166, 333, 486 ms.

Timeout runs: `ABA805F5` (2nd of the first burst, 34 s after `DCDC8520`), `EB8E9820` (first run after the 39-minute gap), `F7D35FD6` (2nd of the 22:02 UTC burst), `59A5CB90` (2 s after the `139CFDD8` capture). A previous custom-exposure lock can explain the two burst follow-ups; it does not clearly cover `EB8E9820`, which started after 39 minutes of silence. `59A5CB90` may have followed a custom lock from the lost `139CFDD8` run, but that run's success row is missing. `docs/activation-experiments.md` records that `optimize_safe_timeout_enabled` deliberately does **not** shorten this wait: metering from a converged auto state is worth more than tail latency.

All 4 timeout runs still verified as converged (residuals −0.03, +0.07, +0.08, +0.13). Timeout is a latency tax and a risk to `E_auto`; the run still proceeds. `compensatedEAuto` already adjusts for `exposureTargetOffset` after timeout.

**Use, don't panic.** Track timeout rate, residual after timeout vs after converge, and whether timeout runs produce larger `verify_initial_error`. Only shorten the 600 ms wait if timeout runs show systematically worse residuals. Add a real `was_lens_switching` signal; `"unknown"` cannot explain the 36%.

### 2.6 Smaller hygiene notes

- `Analytics.sessionTTL` is 30 minutes, but session `9DAC9509` spans 21:09:59–22:27:53 UTC including a 39-minute event gap (21:10:53–21:50:04). Session rotation did not fire. Joins by `session_id` will over-merge idle gaps.
- `capture_success.optimized` means `phase == .ready` at save time. The race shot saved as `optimized=0` while the finder still held `4B556F7A` settings.
- Build 91 successes omit `coach_only` (nil / absent). Labeler treats missing as not coach-only, which is correct for this Pro device, but the key should be explicit.

---

## 3. How to leverage the new telemetry

### 3.1 Immediate (N ≈ 10–100)

**Do now**

1. Treat this dump as a **pipeline smoke test**. Confirm `audit.mjs` → `export.mjs` → `train.mjs` → `export-coreml.py` runs on real 45-dim rows, then **discard the weights**. 9 labeled rows, 3 recipes, 1 device, 1 afternoon, 1 poisoned label (`98DD0628`), and 1 lost run (`139CFDD8`): fitting softmax here would memorize this walk.
2. Keep serving `JSONRecipeScorer`. Shadow stays `no_model` until a real `RecipeScorer.mlmodel` is bundled. Leave synthetic fixtures and the dummy test model (`scripts/dev/generate-dummy-scorer-model.py`) out of any ship path.
3. Fix the three collection bugs in §2.1–2.3 **before** widening TestFlight collection. Scaling a sticky override flag, a lossy Ready burst, and a shutter/AO race will manufacture confident wrong labels.
4. Exercise Also-try on device and in production: tap the chip, confirm `also_try_tap.run_id` equals `joinableRunId` of the parent success, confirm the follow-up run has `trigger=also_try`, `parent_run_id` set, `was_staged=1`, `pin_reason=also_try`, and the **next** manual AO has `was_staged=0`. This export has 5 chips shown and 0 taps.
5. Add the integrity queries in §4 to the weekly loop now, while N is small enough to inspect every failed join by hand.

**Do not do yet**

- Distill JSON → Core ML from these 11 vectors (that copies the teacher, including its mistakes, and teaches nothing from outcomes).
- Flip `RecipeScorerSelector.useCoreML`.
- Rebalance classes or enable `weights.json` `classBalance`. Five of eight candidates have zero labels.
- Tune JSON weights from this afternoon. Top-1 probabilities of 0.23–0.36 on several outdoor frames are a calibration observation for later, after more scenes.

N=11 **can** prove: vectors survive ingest, pin fields work, verify telemetry is populated, shadow fallback is `no_model`, stage timers split AE / inference / apply / verify. N=11 **cannot** estimate recipe accuracy, Also-try keep rate, or Core ML agreement.

### 3.2 Near-term (100–1,000 clean runs, several scenes and devices)

Clean means: success has a 45-dim vector, `was_staged=0`, matching start row, capture `run_id` bound at shutter, and `isDirtyOverride` scoped to the run.

#### Recipe scorer training and calibration

The logging policy is JSON top-1. Outcomes exist only for the served recipe (plus rare Also-try / switch). `debias.mjs` already IPW-weights by logged `top3` probability of the applied recipe, clip `[0.05, 8]`.

Gates before a first real train:

| gate | threshold | why |
|---|---|---|
| usable successes with vector | ≥ 400 | 8 candidates; 11 rows leave most of the simplex empty |
| labeled rows | ≥ 250 | capture / switch / also-try after hygiene |
| labeled rows per recipe JSON serves ≥ 10% of the time | ≥ 30 | below that, IPW explodes |
| recipes with 0 labels | allowed only if exposure share < 5% | this dump: 5/8 at 0 |
| distinct `anon_id` | ≥ 8 | one photographer's outdoor walk is not a prior |
| holdout | by `anon_id` | consecutive runs share a scene |
| `features_v` | ≥ 4 only | already enforced |
| staged / pin | exclude | already enforced |
| capture recipe vs success applied | must match | catches §2.3 |
| success without start | drop + count | catches §2.2 |

Label mix, using existing `weights.json` rules:

- **Implicit keep:** `optimize_photo_captured` within 30 s, no undo/switch. Weight 1.0 only after classification is trustworthy; until then ignore `afterManualOverride`.
- **Explicit reject:** `optimize_undone` — exclude from multinomial CSV (no winner named), keep in the audit.
- **Explicit redirect:** `optimize_recipe_switched` / Also-try. Also-try stays weight 0.35 until a keep-after-also-try label exists (`parent_run_id` join).
- **Dial override:** still unused in this dump. When it appears, `recipe_unchanged=1` + capture is an exposure miss (`ExposureOffsetNet`) and stays a down-weighted recipe positive.

Teacher-student: fit Core ML to JSON `top3` as a prior only as a **regularizer**, then residual-learn from user corrections. Pure distillation cannot beat JSON. Counterfactual recipes stay unobserved; keep IPW on, and log `explored=1` only under the README's low-risk exploration design (Also-try already showing, ε ≈ 0.05, one per session).

Active learning: rank unlabeled successes by small `score_margin` / low `top_p` (this dump: 5/11 chips shown, two margins ≤ 0.07). Those are the frames where a human tap or a later keep is worth the most. Keep exploration off coach-only and first-run guided captures.

Cold start / class imbalance: HDR, leading-lines, sharp-and-in-focus, blur-moving, minimalist had 0 applications here. Until each has ≥ 30 labels, Core ML must fall back to JSON below `confidenceThreshold` 0.5 (`CoreMLRecipeScorer`), matching `train.mjs` selective prediction.

#### Shadow-mode promotion (`CoreMLRecipeScorer`)

Stay on JSON until **all** of these hold on a frozen weekly snapshot:

| gate | promote only if |
|---|---|
| shadow coverage | `shadow_ran=1` on ≥ 95% of successes (today: 0%, `no_model`) |
| top-1 agreement with JSON | ≥ 85% overall; inspect every disagreement with `feature_vector` + `scene_labels` |
| calibrated ECE | ≤ JSON ECE on the same holdout |
| selective accuracy | at max-p ≥ 0.5, accuracy ≥ JSON on covered frames; coverage ≥ 70% |
| override / undo rate | Core ML serve toggle cohort not worse than JSON by > 3 pp (need ≥ 30 users/arm, same rule as admin z-test) |
| latency | Core ML `prediction` p95 ≤ 15 ms; AO p95 not worse than JSON by > 50 ms |
| contract | `CoreMLRecipeScorer.servingFeatureVector` matches logged `%.2f` vectors (`CoreMLRecipeScorerTests`) |

Ship shadow first (already wired: `recipe_scorer_shadow`). Flip the default serve path only after a week of agreement + a manual 8-scene table. Keep JSON fallback on thermal `.critical` and on missing model.

#### Exposure / verify / AE (physics loop)

Join `verify_initial_error`, `verify_residual_ev`, `verify_iterations`, `verify_iso_n` / `verify_shutter_n`, `gpu_clip` / `gpu_crush` / `gpu_hist16`, `e_auto`, `rb_shutter` / `rb_iso`, `ae_converge_timeout`.

This dump already shows the split: planner `plan_residual_ev=0.00` vs meter errors of −0.69 and −0.34 EV on the two face scenes that needed ISO steps. That is an `ExposureOffsetNet` / verify-gain problem. Recipe labels should stay positive when the user keeps the shot.

Weekly cuts:

- share of runs with `|verify_initial_error| > 0.3`
- residual after timeout vs after AE converge
- clip/crush vs residual (highlight recipes vs meter)
- iteration histogram (maxIterations = 2)

If timeout runs show systematically larger initial error, lengthen or retry AE. If they do not, the 600 ms wait is mostly latency.

#### Latency and cold start

Stage budget from this device after warmup: inference ~70–110 ms, apply ~140–300 ms, verify ~140–160 ms (480–750 ms when iterating), AE 5 ms or ~600 ms on timeout. p50 of the 10 post-first runs is 935 ms, dominated by AE-timeout + apply. JSON scoring is the small slice.

Priority:

1. Prewarm Vision/Metal on camera start — kills the 12 s first-run cliff.
2. Keep AE timeout at 600 ms until residual data says otherwise; 36% of runs currently pay it.
3. Once Core ML ships, add `stage_coreml_ms` beside JSON; shadow must not sit on the critical path if it threatens the ~1 s Ready budget.
4. Report latency twice: process-first run vs subsequent. Mixing them makes p95 meaningless (this session's max is 12,312 ms; the next max is 1,513 ms).

#### Looks, subject-change, Also-try

- `look_applied` / `look_undone`: 6 auto applies, 0 undos. Too small to move `LookSuggester.autoApplyThreshold` (0.6). Track undo rate per `look_id` once N ≥ 50 applies.
- `trigger=subject_change`: 2 re-runs, both p ≥ 0.63. Cooldown skips fired twice. Check whether 10 s is hiding useful recipe flips; hold `subjectChangeMinProbability` 0.55 until keep-rate evidence exists.
- Also-try: 5 chips, 0 taps. Either the chip is missed in the chrome or the user was satisfied. Instrument chip impressions vs taps before changing `RecipeDecider` 0.55 / 0.15.

### 3.3 What each field is for

| field | consumer today | next use |
|---|---|---|
| `feature_vector` | train join; Core ML serve contract | training input `f0..f44` |
| `top3` / `score_margin` / `top_p` | IPW propensity; Also-try gate | active learning rank |
| `was_staged` / `pin_*` / `scored_recipe_id` | drop pins from training | Also-try unpin audit |
| `gpu_*` / `e_auto` / `rb_*` | logged on success | exposure residual model |
| `verify_*` | success + override props | verify-loop tuning |
| `capture_after_optimize` | admin capture KPI | training filter **after** §2.1 fix |
| `also_try_tap` | weak runner-up label | exploration / unpin proof |
| `look_applied` / `look_undone` | unused by scorer | look threshold |
| `recipe_scorer_shadow` | agreement once a model exists | promotion gate |
| `optimize_latency_summary` stages | admin latency | cold-start vs AE budget |

---

## 4. Weekly telemetry steering loop

Run after each iOS build that can emit `feature_vector`. Dump with `scripts/train-recipe-scorer` `--mysql` or the SQL below. Scope `app_version` / `props.build`.

### Integrity (block training if any fail)

```sql
-- Success without a 45-dim vector
SELECT COUNT(*) FROM telemetry_events
WHERE event = 'auto_optimize_success'
  AND JSON_UNQUOTE(JSON_EXTRACT(props_json, '$.build')) = '91'
  AND (JSON_EXTRACT(props_json, '$.feature_vector') IS NULL
       OR LENGTH(JSON_UNQUOTE(JSON_EXTRACT(props_json, '$.feature_vector')))
          - LENGTH(REPLACE(JSON_UNQUOTE(JSON_EXTRACT(props_json, '$.feature_vector')), ',', ''))
          <> 44);

-- Capture whose run_id has no success (139CFDD8 class)
SELECT c.props_json FROM telemetry_events c
LEFT JOIN telemetry_events s
  ON s.event = 'auto_optimize_success'
 AND JSON_UNQUOTE(JSON_EXTRACT(s.props_json, '$.run_id'))
   = JSON_UNQUOTE(JSON_EXTRACT(c.props_json, '$.run_id'))
WHERE c.event = 'optimize_photo_captured' AND s.id IS NULL;

-- Capture recipe ≠ success applied recipe (98DD0628 class)
SELECT c.id FROM telemetry_events c
JOIN telemetry_events s
  ON s.event = 'auto_optimize_success'
 AND JSON_UNQUOTE(JSON_EXTRACT(s.props_json, '$.run_id'))
   = JSON_UNQUOTE(JSON_EXTRACT(c.props_json, '$.run_id'))
WHERE c.event = 'optimize_photo_captured'
  AND JSON_UNQUOTE(JSON_EXTRACT(c.props_json, '$.recipe_id'))
   <> JSON_UNQUOTE(JSON_EXTRACT(s.props_json, '$.applied_recipe_id'));
```

Also: `audit.mjs` drop counts; `also_try_tap` followed within 5 s by a success with `pin_reason=also_try`; next manual success `was_staged=0`.

### Product / model (decide, don't just plot)

| metric | this dump (b91) | act when |
|---|---|---|
| vector coverage | 11/11 | < 99% of successes |
| `was_staged=1` share | 0/11 | > 5% after #182 (pin leak) |
| verify converged | 11/11 | < 90% |
| \|residual\| > 0.3 | 0/11 | > 10% |
| AE timeout | 4/11 | > 40% **and** timeout residuals worse |
| inference p95, excluding process-first | 113 ms | > 250 ms |
| process-first inference | 12,004 ms | still > 2,000 ms after prewarm |
| `afterComplete` share | 2/10 | ignore until §2.1 ships; then < 70% means real overrides or a remaining bug |
| Also-try tap / chip shown | 0/5 | investigate chrome if < 5% at N_chips ≥ 50 |
| shadow_ran | 0/11 | expect 0 until a model is bundled |
| labeled rows / recipe | 4 / 3 / 2 / five zeros | no train until §3.2 gates |

Hold the JSON serve path until the promotion table in §3.2 is green for a full week. Re-run this loop on the next build that includes the attribution and dirty-flag fixes; train pre-fix and post-fix labels as separate sets.

---

## 5. Run index (build 91)

| UTC | MST | run | trigger | applied | top_p / margin | Also-try shown | verify | latency ms | capture |
|---|---|---|---|---|---|---|---|---|---|
| 21:10:16 | 2:10:16 PM | `DCDC8520` | manual | sharp-front-to-back | 0.30 / 0.07 | yes | 0 it, −0.02 | 12312 | afterComplete, 14 s |
| 21:10:50 | 2:10:50 PM | `ABA805F5` | manual | panning-sharp-subject | 0.23 / 0.03 | yes | 0 it, −0.03 | 1058 | afterComplete, 3 s |
| 21:50:05 | 2:50:05 PM | `EB8E9820` | manual | panning-sharp-subject | 0.73 / 0.62 | no | 0 it, +0.07 | 1049 | afterManualOverride, 3 s |
| 21:50:14 | 2:50:14 PM | `2155F30C` | manual | sharp-front-to-back | 0.54 / 0.39 | yes | 1 it, −0.03 | 821 | afterManualOverride, 3 s |
| 22:02:00 | 3:02:00 PM | `6EF4FFF1` | manual | sharp-front-to-back | 0.36 / 0.11 | yes | 0 it, +0.10 | 641 | afterManualOverride, 3 s |
| 22:02:06 | 3:02:06 PM | `F7D35FD6` | manual | sharp-front-to-back | 0.36 / 0.13 | yes | 0 it, +0.08 | 1146 | afterManualOverride, 3 s |
| ~22:07:39 | ~3:07:39 PM | `139CFDD8` | (events lost) | panning-sharp-subject | — | — | — | — | afterManualOverride, 8 s |
| 22:07:50 | 3:07:50 PM | `59A5CB90` | manual | portrait-pop | 0.63 / 0.49 | no | 1 it, +0.13 | 1513 | afterManualOverride, 4 s |
| 22:08:10 | 3:08:10 PM | `0C9B2FD1` | subject_change | portrait-pop | 0.64 / 0.49 | no | 2 it, +0.16 | 1498 | none (superseded) |
| 22:08:16 | 3:08:16 PM | `4B556F7A` | subject_change | panning-sharp-subject | 0.63 / 0.36 | no | 0 it, +0.08 | 727 | shutter tapped; capture stolen |
| 22:08:18 | 3:08:18 PM | `98DD0628` | manual | portrait-pop | 0.61 / 0.50 | no | 0 it, +0.08 | 484 | capture logged here, recipe panning, 0 s |
| 22:27:48 | 3:27:48 PM | `0A14060E` | manual | panning-sharp-subject | 0.75 / 0.66 | no | 0 it, −0.02 | 431 | afterManualOverride, 4 s |
