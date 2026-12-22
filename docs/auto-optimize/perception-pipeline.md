# Perception pipeline: multi-rate staleness and hysteresis parity

This note records the verified behavior of `SceneSensor` / `SceneFeatures`
and the tap-time contract Auto Optimize scores against. Cadences below are
the thermal `.nominal` / `.fair` defaults (`SceneSensor.cadence(for:)`).

## Cadences

| Source | Nominal rate | What it updates |
|---|---|---|
| Optical flow + EMA (α = 0.4) | ~5 Hz (`0.2 s`) | `motion.*` raw speeds, `subjectBoxForFlow` is **not** updated here |
| Vision classification + `SemanticHysteresis` | ~1 Hz (`1.0 s`) | `sem.*`, raw `sceneLabels` |
| Face / human / animal / saliency | ~1 Hz | `subject.*`, `faceCount`, `subjectBox` |
| `GPUStatsEngine` histogram / gradient | ~1 Hz | `light.highlightClip` … `light.warmBias` (not `light.ev100n`) |
| Metering / pose / intent | tap (controller push) | `light.ev100n`, `pose.*`, `intent.*` |

Thermal `.serious` halves motion to 2.5 Hz and semantics/GPU to 0.5 Hz, and
skips classification (labels reused, hysteresis **not** advanced). `.critical`
pauses sensing.

Auto Optimize (`AutoOptimizeController`) reads `SceneSensor.current()`. If
`age > 1.0` **or** the snapshot frame predates AE convergence, it calls
`refreshNow` (full classification, subjects, flow, GPU stats). This PR does
not change that controller gate.

## What was stale at tap (before this change)

Verified against the previous `SceneSensor.current()`:

1. **Motion was frozen at the 1 Hz merge.** The 5 Hz EMA kept updating, but
   `current()` returned `slowFeatures`, whose motion fields were copied only
   on the slow tick. Max motion staleness without refresh: **~1 s**, even
   though a ≤0.2 s sample existed. `blur-moving-subjects` weights
   `motion.logSubjectSpeed` at 2.5; `panning-sharp-subject` weights
   `motion.panMatchesSubject` at 2.4. A one-second-old pan/speed reading
   is enough to pick the wrong recipe and the wrong shutter.
2. **`light.ev100n` could be missing or from a previous tap.** Metering is
   pushed only when Auto Optimize starts. The slow tick often ran with
   `sceneEV100 == nil` (`featureVector` then emits `0.5`). The controller
   stamps exposure seconds/ISO after the snapshot and does **not** recompute
   `sceneEV100`. `blur-moving-subjects` and `minimalist-photos` both weight
   `light.ev100n` at −2.0.
3. **~1 Hz labels and subjects** stay up to 1 s old when the controller
   skips refresh (`age ≤ 1` and the frame postdates convergence). On a
   moving subject the box used for 5 Hz flow is also up to 1 s old, so
   subject-relative speed can collapse if the subject has left the old box.

Raising the idle Vision rate would spend thermal/battery budget on every
viewfinder second. The cheaper fix is tap-time: overlay the live 5 Hz EMA
and metering/pose, and treat moving-subject + labels older than 0.4 s as
stale enough to trip the existing `age > 1` refresh.

## The 45 features at Auto Optimize tap

`nominalHz` is nil when the value is stamped at tap rather than on a sensing
cadence. Max staleness assumes `.nominal` / `.fair` and a snapshot the
controller accepts without `refreshNow`. After `refreshNow`, classification,
subjects, GPU stats, and flow are from the newest frame (flow still needs a
previous buffer 50–500 ms apart).

| # | Feature | Source | Rate | Max staleness at tap (no refresh) |
|---|---|---|---|---|
| 0 | `sem.person` | classification + hysteresis | 1 Hz | 1.0 s (0.4 s if moving-subject refresh fires) |
| 1 | `sem.animal` | classification + hysteresis | 1 Hz | same |
| 2 | `sem.vehicle` | classification + hysteresis | 1 Hz | same |
| 3 | `sem.bicycleOrSport` | classification + hysteresis | 1 Hz | same |
| 4 | `sem.water` | classification + hysteresis | 1 Hz | same |
| 5 | `sem.food` | classification + hysteresis | 1 Hz | same |
| 6 | `sem.landscape` | classification + hysteresis | 1 Hz | same |
| 7 | `sem.sky` | classification + hysteresis | 1 Hz | same |
| 8 | `sem.sunsetOrSunrise` | classification + hysteresis | 1 Hz | same |
| 9 | `sem.nightOrLights` | classification + hysteresis | 1 Hz | same |
| 10 | `sem.architecture` | classification + hysteresis | 1 Hz | same |
| 11 | `sem.plantOrFlower` | classification + hysteresis | 1 Hz | same |
| 12 | `sem.indoor` | classification + hysteresis | 1 Hz | same |
| 13 | `subject.present` | subject detection | 1 Hz | 1.0 s |
| 14 | `subject.kind.face` | subject detection | 1 Hz | 1.0 s |
| 15 | `subject.kind.human` | subject detection | 1 Hz | 1.0 s |
| 16 | `subject.kind.animal` | subject detection | 1 Hz | 1.0 s |
| 17 | `subject.kind.salientObject` | subject detection | 1 Hz | 1.0 s |
| 18 | `subject.areaFraction` | subject detection | 1 Hz | 1.0 s |
| 19 | `subject.centerX` | subject detection | 1 Hz | 1.0 s |
| 20 | `subject.centerY` | subject detection | 1 Hz | 1.0 s |
| 21 | `motion.logSubjectSpeed` | optical-flow EMA, overlaid at tap | 5 Hz | ~0.2 s |
| 22 | `motion.logBackgroundSpeed` | optical-flow EMA, overlaid at tap | 5 Hz | ~0.2 s |
| 23 | `motion.logRelativeSpeed` | optical-flow EMA, overlaid at tap | 5 Hz | ~0.2 s |
| 24 | `motion.panMatchesSubject` | optical-flow EMA, overlaid at tap | 5 Hz | ~0.2 s |
| 25 | `motion.directionX` | optical-flow EMA, overlaid at tap | 5 Hz | ~0.2 s |
| 26 | `motion.directionY` | optical-flow EMA, overlaid at tap | 5 Hz | ~0.2 s |
| 27 | `light.ev100n` | metering, overlaid at tap | tap | ~0 after `updateMetering` |
| 28 | `light.highlightClip` | GPU stats | 1 Hz | 1.0 s |
| 29 | `light.shadowCrush` | GPU stats | 1 Hz | 1.0 s |
| 30 | `light.spreadStopsN` | GPU stats | 1 Hz | 1.0 s |
| 31 | `light.subjectDeltaStopsN` | GPU/CPU luma in the 1 Hz subject box | 1 Hz | 1.0 s |
| 32 | `light.warmBias` | GPU stats | 1 Hz | 1.0 s |
| 33 | `pose.elevationN` | pose, overlaid at tap | tap | ~0 after `updatePose` |
| 34 | `pose.shakeLog` | pose, overlaid at tap | tap | ~0 after `updatePose` |
| 35–44 | `intent.*` | typed/dictated note, stamped by the controller | tap | 0 at score time |

`SceneFeatures.featureProvenance` is the machine-readable form of this table
and is locked to `vectorFeatureNames` by unit test.

`SceneSnapshot.freshness` carries per-source timestamps (`motionAt`,
`classificationAt`, `subjectAt`, `gpuStatsAt`, `meteringAt`, `poseAt`,
`snapshotAt`). `age` is the oldest ~1 Hz scoring source, inflated above 1 s
when a moving subject (`relative/subject speed > 250 px/s` or a deliberate
pan) is paired with classification older than 0.4 s.

Subject-box lag for flow remains 1 Hz: running detectors at 5 Hz is the
thermal cost this change avoids. Tap-time `refreshNow` still redetects.

## Semantic hysteresis train/serve parity

`SemanticHysteresis`: enter at confidence ≥ 0.5, stay active until the
confidence drops **below** 0.35. Output is the current confidence while
active, otherwise the group is omitted (`featureVector` reads missing as 0).

The filter is **frame-history dependent**. The same 0.40 observation is:

- **off** on a cold start (never reached 0.5)
- **on** after the group has already entered (0.40 ≥ 0.35)

Logged training rows (`auto_optimize_success.feature_vector`) and live
scoring both read `SceneFeatures.featureVector()` built from the sensor
snapshot. Parity therefore requires every scoring path to share one
hysteresis instance and to apply it the same way:

| Path | Classification input | Hysteresis |
|---|---|---|
| 1 Hz slow tick | raw `VNClassifyImageRequest` groups | `filter` on the live instance |
| Tap `current()` without refresh | groups already filtered on the last tick | no second filter |
| Tap `refreshNow` (`age > 1` or predates convergence) | fresh raw groups | `filter` on the **same** live instance |
| Probe-JPEG fallback | fresh raw groups | same |
| Thermal `.serious` slow tick | classification skipped | reuse last groups; do **not** advance state |

Cold start vs `refreshNow` after history is supposed to differ. What must
not differ is train vs serve for the **same** tap: both see the live
instance after that tap's filter (or the last tick, if no refresh ran).

Fixes in this change:

- One `applySemanticStabilization` entry point for tick, `refreshNow`, and
  probe fallback.
- Reset hysteresis when the camera tab becomes visible again, and on
  `stop()`. Hidden time breaks consecutive-frame history; keeping a warmed
  water label after the user returns pointing at a person is a serve bug.
- `refreshNow` folds fresh flow into the same 5 Hz EMA `current()` overlays,
  so the refresh and no-refresh tap paths score comparable motion stats.

`sceneLabels` (top-5 raw identifiers) are **not** hysteresis-filtered. The
JSON scorer's `SceneLabelRecipeMapper` boosts use those raw labels. The
45-dim Core ML vector uses only post-hysteresis `sem.*`.

## Tests

- `SceneSensorTests`: rising edge, falling edge, cold vs warmed 0.40,
  tap-time refresh on a shared instance, reset, overlay, moving-subject
  age inflation, missing-classification staleness.
- `SceneFeaturesTests`: provenance covers all 45 names; metering overlay
  recomputes EV100; motion overlay replaces the 1 Hz merge.
