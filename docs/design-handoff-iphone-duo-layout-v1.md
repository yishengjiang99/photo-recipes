# ProTune on iPhone Duo — layout v1

Apple’s iPhone Duo has a 5.4-inch outer display and a 7.6-inch inner display.
This note is the layout ProTune ships for that device. Regular iPhones keep the
current stacked camera, library, and Edit tab.

Sources: [Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo),
[Preparing your app for iPhone Duo](https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo),
[Build a great camera experience for iPhone Duo](https://developer.apple.com/videos/play/tech-talks/111465/).

## Rules from Apple

- Choose layout from size class and the scene size. Do not branch on device name.
- Compact width (outer display, and every regular iPhone) keeps one column.
- Regular width (inner display) may show a second level of hierarchy beside the first.
- Keep the same features and the same state when the device opens or closes.
- Keep controls near the content they change. Camera is a full-bleed finder, so
  the shutter row stays on the preview.
- Photo/Video stays left of the shutter. Taps on that control must not focus.

## Outer display

The outer panel is wider and shorter than a regular iPhone (about 466 × 678 pt).
ProTune keeps the stacked finder:

- Flash, flip, and overflow on top
- Live preview in the middle
- Scene field, then the shutter row: last photo and Photo/Video on the left,
  shutter in the center, Optimize on the right
- Look rail and controls drawer stay on the finder edges, same as a regular iPhone

Compact chrome already applies because the outer display is shorter than 700 pt.
The shutter row still fits at 466 pt, so the buttons stay uncrowded.

## Inner display

The inner panel is regular width (about 669 × 951 pt in portrait). ProTune opens
a second pane:

| Tab | Leading pane | Trailing pane |
| --- | --- | --- |
| Camera | Live preview and the same shutter row | Recipes, manual controls, Creative Looks |
| Library | Recipe list | Selected recipe |
| Edit | Photo or import panel | Chat, chips, and composer |

The camera inspector replaces the slide-out drawer and look rail on the inner
display so the finder stays clear. Overflow “Controls” and “Looks” switch the
inspector tab.

When the device is partly folded like a book, the split already puts the preview
on one side of the hinge and the inspector on the other.

## State across fold and unfold

`CameraWorkspace` owns the capture session, Auto Optimize, scene note, Photo/Video
mode, last capture, and inspector tab. `EditorSessionStore` owns the open edit
and its draft. `CameraRouter.librarySelectedRecipeId` owns the library detail.
Those objects live on `AppModel`, so a display change does not recreate them.

## SDK note

Reserved-region APIs, arrangement views, and the virtual front camera ship with
the iOS 27.1 SDK. This change stays on size classes and shared state so it
builds with the current project. After the iOS 27 SDK upgrade, fold-aware
reserved regions and the Duo camera-direction coordinator can refine the same
split. Full-screen Duo chrome also needs that SDK: apps built with Xcode 26 and
earlier do not extend under the status bar and camera.

## Screenshots

App Store sizes, from Apple’s screenshot specifications:

- Outer: 1398 × 2034 or 2034 × 1398
- Inner: 2007 × 2853 or 2853 × 2007

Listing frames live in `docs/asc/screenshots/en-US/` as `iphone-duo-outer-*` and
`iphone-duo-inner-*`. Headlines match the ProTune 2.0 set.
