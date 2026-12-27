# Remote Config — Recipe Scorer Weights

How ProTune's recipe-scorer weights stopped requiring an app release.
Shipped 2026-12-26. This doc is the operating manual: a new engineer (or
anyone, months later) should be able to publish, verify, and roll back a
weights change from this file alone.

## What this is

The Auto Optimize recipe scorer (`JSONRecipeScorer`) is a small rule
model: each recipe is a weighted sum over the 45-feature scene vector,
plus a bias, run through a softmax with a temperature and an intent
bonus. The *logic* — feature extraction, the scoring math, the decision
rule — ships in the app binary. The *numbers* — per-recipe weights and
biases, `temperature`, `intentBonus` — are data.

Remote config means those numbers also arrive as data from our own
server, as a versioned payload the app fetches, validates, caches, and
applies. Retuning the scorer (say, HDR is winning too often at night) is
now: edit one JSON file, bump its version, deploy the server, watch
telemetry. No build, no App Store review.

**What it is NOT:**

- **Not downloaded code.** The payload is numbers in a fixed schema,
  interpreted by scoring code that shipped in the binary. Nothing in the
  payload can add behavior, name a function, or change control flow.
  This is the standard remote-config pattern (the same category as
  Firebase Remote Config) and is squarely within App Store rules —
  Guideline 2.5.2 prohibits downloading *executable code* that changes
  app functionality; data files and configuration are explicitly normal.
- **Not a feature-flag system.** Flags (on/off switches) live in
  `FeatureFlags` / UserDefaults and are a different mechanism. This
  channel carries numeric model parameters only.
- **Not user-facing configuration.** End users never see or edit it.

## Architecture

### Pieces

| Piece | Where |
|---|---|
| Weights file (single source of truth) | `server/scorer-weights.json` |
| Server validation + route | `server/scorerWeights.ts` |
| Endpoint | `GET /api/scorer-weights` (mounted in `server/index.ts`) |
| Server tests | `server/scorerWeights.test.ts` |
| App payload / validator / store | `ios/PhotoRecipes/Services/ScorerWeights.swift` |
| App fetch | `APIClient.scorerWeights()` (`ios/PhotoRecipes/Services/APIClient.swift`) |
| Fetch trigger | `CameraView.startCameraPipeline()` (beside `VisionWarmup`) |
| Scorer consumption | `JSONRecipeScorer()` reads `ScorerWeightsStore.shared.effectiveModel()` |
| Bundled fallback | `ios/PhotoRecipes/Resources/recipe-scorer-v1.json` |
| App tests | `ios/PhotoRecipesTests/ScorerWeightsTests.swift` |

### Payload format

`GET /api/scorer-weights` returns the contents of
`server/scorer-weights.json`, verbatim:

```json
{
  "version": "2026-12-26.1",
  "featureSchemaVersion": 4,
  "model": {
    "schemaVersion": 1,
    "temperature": 1.0,
    "intentBonus": 4.0,
    "featureOrder": ["sem.person", "…45 names…"],
    "recipes": {
      "portrait-pop": { "bias": -0.5, "weights": { "subject.kind.face": 3.0 } }
    }
  }
}
```

- `version` — the weights version (see Versioning).
- `featureSchemaVersion` — the `SceneFeatures` schema the weights were
  tuned against (`SceneFeatures.currentSchemaVersion`, currently **4**).
  This is the targeting field: weights index features by name *and* by
  position in `featureOrder`, so weights tuned for one schema are
  meaningless — and dangerous — under another.
- `model` — exactly the shape of the bundled `recipe-scorer-v1.json`
  (minus its `_comment`): `schemaVersion` is the weights-*file format*
  version (currently 1), `temperature` / `intentBonus` are the softmax
  parameters, `featureOrder` is the 45-name feature contract, and
  `recipes` maps recipe id → `{ bias, weights: { featureName: weight } }`.

The first published payload (`2026-12-26.1`) is numerically identical to
the bundled weights — the delivery mechanism shipped first, retunes
follow as their own publishes. `server/scorerWeights.test.ts` pins that
equivalence in CI: it deep-compares the served model against the bundled
iOS file, so the two cannot silently drift apart. A deliberate retune
must update that test's expectation in the same commit (by updating the
bundled file too, or by changing the test to assert the intended
divergence — see Publishing).

### Versioning

Versions are **`YYYY-MM-DD.N`** (publish date + a per-day counter:
`2026-12-26.1`, `2026-12-26.2`, `2027-01-03.1`, …). The scheme is
deliberate:

- Lexicographic string order == publish order, so "is this newer?" is a
  plain `>` compare on both server and app — no parser, no semver
  library, no ambiguity.
- The date makes a version self-dating in telemetry months later.
- Versions are **monotonic**: the app only accepts a payload whose
  version is strictly greater than the one in effect. An old payload
  served by a stale mirror or a replayed response is ignored. This is
  also what makes rollback safe (below).

### The app flow

`ScorerWeightsStore` (a singleton, NSLock-guarded) owns the weights in
effect. Its lifecycle:

1. **Launch.** The store loads its disk cache
   (`Library/Caches/scorer-weights-cache.json`). The cached payload is
   re-validated against the *current* build — a cache written for
   feature schema 4 is rejected by a future build running schema 5.
   Valid cache → those weights are in effect, source `remote`. No cache
   or invalid cache → the **bundled weights** are in effect, source
   `bundled`, version `bundled-v1`.
2. **Fetch.** When the camera pipeline first starts (the app's
   session-start moment, same hook as `VisionWarmup`),
   `refreshIfNeeded()` fires exactly once per process: a background
   `GET /api/scorer-weights` via `APIClient`. It never blocks the
   camera, the first frame, or an Auto Optimize run.
3. **Validate.** The payload must pass every check in
   `ScorerWeightsValidator` (next section). Any failure → dropped whole,
   log only.
4. **Version gate.** A valid payload whose version is not strictly
   newer than the remote version already in effect is ignored.
5. **Persist + swap.** An accepted payload is written to the disk cache
   (atomic write) and becomes the store's snapshot. Because
   `JSONRecipeScorer` is constructed fresh for every Auto Optimize run
   and reads the store at construction, the new weights apply **from the
   next run onward** — a run already scoring keeps the weights it
   started with. There are no mid-run swaps.
6. **Core ML shadow path.** `CoreMLRecipeScorer` takes its intent bonus
   from the JSON scorer, so it follows the same effective weights; the
   served pick is still JSON unless the experimental serve toggle is on.

### The bundled safety net

`recipe-scorer-v1.json` stays in the app forever as the fallback. Every
failure mode lands on it: no network, first launch before any fetch,
server down, endpoint 500, malformed payload, schema mismatch, stale
version. The worst case of any remote-config failure is "the app behaves
exactly as it did before remote config existed."

## Validation — what gets rejected

Both sides validate (the server validates its own file at boot and
refuses to serve an invalid one; the app validates again before use —
the server is never trusted just because it's ours). A payload is
rejected whole if **any** of these fail:

- `version` missing or not matching `YYYY-MM-DD.N`.
- `featureSchemaVersion` ≠ this build's `SceneFeatures.currentSchemaVersion`.
- `model.schemaVersion` ≠ 1 (the weights-file format this build consumes).
- `model.featureOrder` ≠ `SceneFeatures.vectorFeatureNames`, exactly
  (order matters — it is the positional contract with the feature vector
  and the Core ML model).
- `temperature` not finite, ≤ 0, or > 10. `intentBonus` not finite,
  < 0, or > 20.
- Any auto-select candidate recipe missing from `recipes` (a payload
  may not silently shrink the candidate set).
- Any recipe id not in `SceneFeatures.recipeOrder`, any weight keyed on
  a feature not in `featureOrder`.
- Any bias or weight non-finite or with magnitude > 100.

Consequences, stated as guarantees:

- A bad payload can never crash scoring, produce NaN probabilities, or
  remove a recipe. It can only be ignored.
- A payload for the wrong feature schema can never apply — this is the
  one catastrophic case (weights indexing the wrong features) and it is
  structurally excluded.
- The server can never push weights *down* a version: replayed or
  stale responses are no-ops.

## Operations

### Publish a new weights version

1. Edit `server/scorer-weights.json`:
   - Change **only** the weight/bias/temperature/intentBonus values you
     intend to change. One retune per publish (see Guardrails).
   - Bump `version` to today's date with the next counter
     (`YYYY-MM-DD.N`, strictly greater than the live version).
   - Leave `featureSchemaVersion` alone unless the app just shipped a
     new feature schema (in which case set it to the new
     `SceneFeatures.currentSchemaVersion` — and note that only app
     builds with that schema will accept the payload; older builds keep
     their bundled/cache weights, which is the intended targeting).
2. If the retune is meant to be permanent, also update the bundled
   `ios/PhotoRecipes/Resources/recipe-scorer-v1.json` to the same values
   in the same commit, so fresh installs start from the tuned weights
   and the server equivalence test stays green. (If the change is an
   experiment you may roll back, update the equivalence test instead to
   record the intended divergence — and say so in the commit message.)
3. Run `npm run check` (includes the server tests and the equivalence
   pin). Push to main.
4. Deploy the server the normal way (`deploy.sh` — the weights file is
   bundled into `server-dist` at build time by esbuild, so a server
   deploy is required; there is no runtime file to hot-swap).
5. Verify (next section).

Propagation: devices pick the payload up at their next app launch
(camera start) — there is no push. Expect adoption over hours–days as
users open the app, not minutes.

### Verify a publish took effect

Every `recipe_scorer_shadow` event and every `auto_optimize_success`
event now carries:

- `weights_version` — the version in effect for that run
  (`bundled-v1` before any successful fetch, else the payload version).
- `weights_source` — `remote` or `bundled`.

A healthy publish looks like:

1. Within the first day, events with the new `weights_version` and
   `weights_source=remote` appear and grow as a share of runs; the old
   version's share decays toward zero as apps relaunch. A long tail of
   `bundled-v1` is normal (devices that haven't relaunched, offline
   devices, app versions predating remote config emit no such props at
   all).
2. The scorer outputs move the way the retune intended — watch
   `json_top_id` distribution and `json_top2_margin` on
   `recipe_scorer_shadow` for the scenes you targeted (the sample-log
   tabulation workflow in `scorer-photo-samples.md` is the before/after
   comparison).
3. No rise in `auto_optimize_fail` / `no_recipe` errors. (A payload that
   failed validation would show up as *no adoption* — devices staying on
   the previous version — never as errors.)

If adoption is zero after devices have had a launch cycle, the payload
is being rejected: check the server is actually serving the new version
(`curl https://grepawk.com/api/scorer-weights | head`), then suspect
validation (version format and `featureSchemaVersion` are the usual
culprits).

### Roll back

Rollback is a publish, not a time machine — versions only move forward:

1. Set the values in `server/scorer-weights.json` back to the previous
   known-good values (git history of the file has them:
   `git log --follow server/scorer-weights.json`).
2. Bump `version` to a NEW `YYYY-MM-DD.N` higher than the bad publish.
   Do **not** re-serve the old version string — devices that already
   took the bad version would ignore it (not newer), and would be stuck.
3. `npm run check`, push, deploy, verify as above: telemetry should
   show the new version adopted with the old values' scoring signature.

Devices that never fetched the bad version simply skip it. Devices that
did are fixed at their next launch after the rollback deploy. No app
release is ever needed for a rollback.

## Guardrails for future editors

- **One change per publish.** A publish that retunes three recipes at
  once makes the telemetry delta unattributable. Split it.
- **Never retune and restructure in the same publish.** Don't change
  values and `featureOrder`/`featureSchemaVersion` together; schema
  changes ride app releases, value changes ride this channel.
- **Keep versions sortable.** Always `YYYY-MM-DD.N`, always strictly
  increasing. A malformed version is rejected by both validators.
- **The bundled file is the floor.** Any change to served values that
  proves itself should be mirrored into
  `ios/PhotoRecipes/Resources/recipe-scorer-v1.json` so the fallback
  doesn't silently become ancient history. The equivalence test exists
  to force this conversation in code review.
- **Don't widen the payload casually.** New fields must be optional for
  old app builds (they ignore unknown keys) and must go through the
  validators on both sides in the same change.
- **Never put behavior in the payload.** If a change needs a new feature,
  a new formula, or a new decision rule, that's an app release. This
  channel moves numbers inside the shipped formula only.

## Future scope

Could ride this channel later, with the same validate/cache/fallback
machinery (each would be its own payload section or sibling endpoint,
its own validator, and its own telemetry version props):

- The decision thresholds in `RecipeDecider` (the 0.55 probability /
  0.15 margin Also-try cutoffs).
- Scene-label boost magnitudes in `SceneLabelRecipeMapper`
  (currently constants in code).
- Look-suggestion thresholds in `LookSuggester`.
- The label→group mapping in `scene-label-groups.json` (data already;
  would need the same schema targeting).

Deliberately stays in the binary:

- Feature extraction and the feature schema itself (a schema change
  invalidates every weights file by construction).
- The scoring formula, the selfie bias, and the decision rule's shape.
- Anything safety- or exposure-related: `ExposurePlanner`,
  `SettingsSolver`, the motion floor, verify loop parameters. Exposure
  behavior changes ship in reviewed builds, not config pushes.
- The Core ML model file (`.mlmodelc`) — a different delivery problem
  (large binary, compiled artifact), not this channel.
