# Simulator camera tests

Runs the real ProTune app in iOS simulators with pictures arriving as if from a camera. The app's own camera
code does the work: finder, scene sensing, recipes, Auto Optimize, look baking and photo metadata.

You need a Mac with Xcode 27 and `brew install xcodegen`.

## Run

```sh
npm run sim:camera                                       # smoke tests on this checkout
npm run sim:camera -- --tests SmokeTests/testStillMatchesPreview
npm run sim:camera -- --tests RecipeSurvey --recipes look-street-bw,night-candlelight
npm run sim:camera -- --reuse-build --tests all          # skip building
npm run sim:camera -- --out /tmp/run-a --sims 1          # choose the output folder and simulator count
npm run sim:camera -- --help                             # every option
```

The command builds, starts simulators, runs the tests, prints a summary and shuts its simulators down, also after
a failure or Ctrl-C. It exits with 0 only when every test passed.

### Compare two versions

```sh
npm run sim:camera -- --app before=2cce760 --app after=e3ab24d --tests RecipeSurvey/testEachFromReset
```

`--app` takes a git ref or a folder that contains `ios/`. Only the harness is added to it, never other changes of this
checkout, so refs from before the harness existed work too. No branch or worktree is touched. Both versions run the
tests in this checkout. The gallery puts the two side by side and marks changed values; `results.json` lists them under
`compare`. The exit code follows the last `--app`.

`RecipeSurvey` has three tests, for all recipes or the ones in `--recipes`:

- `testEachFromReset`: each recipe on a reset camera.
- `testEachAfterThePrevious`: each recipe on top of the one before, to find settings that are left behind.
- `testLightChangesAfterApplying`: applies in `--scene`, then changes the light to `--scene-after`.

### Webcam

```sh
npm run sim:camera -- --source live --webcam "MacBook Pro Camera" --minutes 5
```

One webcam process serves every simulator and every run. It is on only while tests run: it stops when no run uses
it, when a Zoom meeting starts, when the screen is locked, and at the time limit, and deletes its last frame. If it
stops early, the run ends too, and tests that did not finish count as not run. The command does not start it while a
Zoom meeting is open. Other video call apps are not detected, so check for those
yourself. The first use asks for camera permission for your terminal.

Screenshots and photos from a live run show whatever the webcam saw. The command refuses an output folder that git
could pick up. Never commit or upload these pictures.

### Load

At most 3 simulators are booted on the Mac, counting ones that other tools started. They start one at a time, and
only one build runs at a time. When the load is above four times the core count, the command waits up to 10 minutes
and then stops with a message. Several runs at once are safe; they share these limits.
A run asks the Mac not to sleep when idle. That does not help a Mac that is already asleep and only wakes briefly in
the background: tests stall or look very slow until someone wakes it. Check a strange test time against `pmset -g log`.

Simulators are named `simcam-1`, `simcam-2` and so on. They are shut down after a run and kept for the next one.
`npm run sim:camera -- --delete-sims` deletes the ones not in use. No other simulator is ever changed. Do not run
other tests on these: a run that ends shuts its simulator down.

## Output

- `results.json`: status, time, failure messages and pictures of each test, and what reached the network.
- `<label>/tests/<Class.test>/`: numbered screenshots, each with a `.json` of the camera state at that moment, the
  finished photos, `state.json` (latest state) and `history.jsonl` (every change).
- `<label>/xcodebuild-N.log` and `result-N.xcresult`.

The gallery address is printed at the start. It works on this Mac only and closes with the run. To open it later:
`node scripts/sim-camera/gallery.mjs <output folder>`. A folder that holds several outputs works too.

Builds, simulator records and default outputs live in `~/Library/Caches/protune-sim-camera`. Set
`SIM_CAMERA_HOME` to use another place.

## Add a test

Add a class to `ios/SimCameraUITests/`. It is found by name, with no list to update.

```swift
final class MacroTests: SimCameraTestCase {
    func testMacroZoomsInWithoutAnUltrawide() throws {
        try launch(scene: "indoor", profile: "16e")
        let state = try applyRecipe("everyday-macro-detail")   // id or title
        XCTAssertGreaterThan(state.device?.zoom ?? 0, 1.5)
        snap("macro")                                          // screenshot plus state, for the gallery
    }
}
```

Assert on the state, not on screenshots. `state.app` is what the app believes. `state.device` is what the camera
was really told; `device.stops` is how much brighter (+) or darker (−) than correct the picture is. Helpers:
`applyRecipe`, `applyFromLibrary`, `takePhoto`, `runAutoOptimize`, `switchTo`, `dismissSheets`, `settled`,
`waitFor` and `send`, which changes the light or a camera setting mid-test. They wait on the state, so do not add
sleeps. Each launch starts like a new install unless you pass `keepData: true`.

## What is real and what is simulated

Real: all app code, including clamping, recipe order, Auto Optimize, looks, metadata and saving to Photos.

Simulated by arithmetic, so good for finding wrong settings but no proof of how an iPhone photo looks:

- Exposure. Brightness follows shutter × ISO against the light you choose. EV bias does nothing once exposure is
  custom, as Apple documents. An out-of-range value stops the app, as on a phone.
- White balance. Auto is always perfect. A lock tints the picture when the light has another temperature. Real
  gains, and iPhone's habit of leaving some warmth, differ.
- Lens limits are round numbers: 1/20000 to 1 s, ISO 50 to 6400 (3200 on the other lenses). Each lens also
  reports how close it focuses. The ultrawide has autofocus on `pro` only.

Not simulated:

- An ultrawide or telephoto view. The lens choice is recorded and its limits apply, but the picture stays the
  same. Zoom crops the picture.
- Noise at high ISO, motion blur, depth of field, sharpness, HDR, flash and torch light, low-light boost.
- Metering on a tapped point or a face. The whole scene has one brightness.
- Recording video. Switching to video works; the record button reports that recording is unavailable.
- Rotation, and a separate front view. The front camera shows the same picture mirrored; photos are portrait.
- Smooth frame rates. Frames arrive about 10 times a second, and the picture has the source's resolution.

## Network

The app starts with a block on every request it makes, including the Facebook SDK's, before anything is sent.
`testOfflineHolds` proves it against a small server on this Mac, and the runner also watches the app for open
connections. Requests that iOS makes for the app, such as StoreKit's price lookup, are outside the block.

None of this is in device or Release builds: the code is inside `#if DEBUG && targetEnvironment(simulator)`, which
`npm run check:rules` enforces.
