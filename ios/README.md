# ProTune AI Camera for iPhone

SwiftUI app for iOS 17+. Bundle ID `com.ragnus.mvp`, team `83D36RPMUM`. The tabs are Camera, Edit, Library, Coach
and Settings.

## Build and run

```bash
brew install xcodegen
cd ios
xcodegen generate
open PhotoRecipes.xcodeproj
```

- `project.yml` is the source of truth. The checked-in Xcode project drifts, so CI regenerates it for every build.
- CI builds with Xcode 27.
- Use a real iPhone for anything that touches the camera.
- The app talks to `https://photo.grepawk.com`. To use a local server from the simulator, set
  **Settings → API base URL** to `http://localhost:8787`.
- The Edit tab uses a different server, the FinalCap API at `https://grepawk.com`.
- To test purchases locally, choose `PhotoRecipes/Resources/Products.storekit` under
  Edit Scheme → Run → Options → StoreKit Configuration.

## Auto Optimize

It runs on the phone and needs no network:

1. **Sense.** `SceneSensor` combines scene labels, subject, motion, light and hand shake into `SceneFeatures`.
2. **Score.** `RecipeScorer` ranks eight of the ten core recipes. If the result is close, the runner-up appears as
   "Also try". Choosing a recipe yourself skips this step.
3. **Solve.** `SettingsSolver` turns the recipe into shutter, ISO and other targets for this phone and scene.
4. **Apply.** `CameraSession.applyPhoneTargets` sets the camera. Voice input goes through the same path.
5. **Verify.** `ExposureVerifyLoop` checks the result and corrects exposure.

**Cloud refine** is optional and off by default in Settings. It asks `/api/recommend` to adjust settings within the
chosen recipe and never blocks the shutter.

Rules to keep:

- Skip any setting the phone doesn't support; don't fail the whole apply. The full list of settings is in
  [docs/agentic-prompt-v2.md](../docs/agentic-prompt-v2.md).
- Never show aperture, ND or tripod as applied. They are advice only.
- A creative look must appear in both the preview and the saved photo. `previewLUT` affects the preview only.
- Bracket bursts are up to nine photos taken one after another with different EV, so moving subjects won't line up.

More detail:

- [Perception pipeline](../docs/auto-optimize/perception-pipeline.md): sensing rates and smoothing
- [Remote config](../docs/remote-config.md): changing scorer weights without an app release
- [Scorer training](../scripts/train-recipe-scorer/README.md): the future Core ML scorer; JSON weights are used today

## Purchases and limits

Sell Pro only through the App Store. Never link to the web Stripe checkout from the app.

| Plan | Product ID | Price |
|---|---|---|
| Yearly (primary) | `com.ragnus.mvp.pro.yearly` | $59.99 |
| Monthly | `com.ragnus.mvp.pro.monthly` | $7.99 |

Both have a 7-day free trial. The IDs must match in `StoreKitManager.swift`, `Products.storekit`, the server
settings and App Store Connect.

The server checks each purchase with Apple at `POST /api/iap/verify`, using the `APPLE_IAP_*` settings in
[.env.example](../.env.example). Without them, production rejects purchases, and a local server accepts them
**without checking the signature**.

`FreeOptimizeQuota` counts free Auto Optimize runs, successful ones only. `EntitlementsStore.canApplyDials` decides
whether settings are applied or only shown. The [main README](../README.md#free-and-pro) covers the limits.

## Push

The app asks for permission after the first successful Auto Optimize or first photo, never at launch for a new user.
Notifications open `photo-recipes://auto-optimize`. Debug builds use Apple's development push service; Release and
TestFlight builds use production. See [docs/push-lifecycle.md](../docs/push-lifecycle.md).

## TestFlight

Run **Actions → iOS TestFlight → Run workflow**. Set `marketing_version` higher than the live App Store version; the
build number is the workflow run number. App Store listing and submission notes are in [docs/asc/](../docs/asc/).

Check on a real iPhone before release:

- [ ] Auto Optimize changes the live camera settings, and the saved photo matches the preview.
- [ ] With dials locked for free users, it shows the settings without applying them.
- [ ] Reaching the free limit opens the paywall, and a sandbox purchase and restore both unlock Pro.
- [ ] Coach gives a recommendation from text and from a photo.
- [ ] An edit made in the Edit tab saves to Photos.
- [ ] The notification prompt appears once, at the right time, and tapping a notification opens the camera.
