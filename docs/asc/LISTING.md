# App Store listing — ProTune AI Camera (en-US)

Source of truth for the ASC listing. `scripts/asc/upload_photo_recipes_listing.py` reads the
fastlane-layout files under `docs/asc/metadata/` and pushes them to App Store Connect
(bundle `com.ragnus.mvp`). Limits are Apple's. Never use the word "Grok" anywhere in the
upload-ready listing (Apple rejected it on the sister app before); say "AI" / "Auto Optimize".

The fenced Subtitle / Promotional text / Keywords / Description / What's New blocks are the
**upload-ready** copy and must equal `metadata/en-US/*.txt` (fastlane deliver layout).
Check: `python3 docs/asc/check_copy.py`.

Status: ProTune 2.0 listing copy, grounded in `main`, with competitor-benchmarked
subtitle / keywords / promotional text and the on-device claim moved into the opening
description paragraph. **Not uploaded and not submitted.**
Upload + verify with the manual workflow `ASC Photo Recipes upload listing`
(`asc-photo-recipes-upload.yml`, VERIFY_ONLY=true for a dry run). Submitting for review is a
separate manual step (`asc-submit-app-store.yml`), run by the owner only. The 2.0 iPhone
screenshots are in `docs/asc/screenshots/en-US/` (`iphone-69-*.png` uploaded as
`APP_IPHONE_67`, `iphone-65-*.png` as `APP_IPHONE_65`). Do not run a listing upload or
submit until the owner is ready.

PR #195 (everyday / night / color-look / video preset packs) is not on `main`. This copy does
not mention those packs.

## Name (30)
```
ProTune AI Camera
```

Keep the current name. It keeps brand and search equity, and this name already survived a
trademark rejection (Sep 2026).

## Subtitle (30)
```
Auto Sets Shutter, ISO & Color
```

## Promotional text (170)
```
One tap sets your iPhone camera for the scene: shutter, ISO, white balance and color. ProTune 2.0 adds Video mode, a cleaner camera, and a built-in Edit tab.
```

## Keywords (100, comma-separated, no spaces after commas)
```
manual,dslr,exposure,night,preset,selfie,editor,filter,looks,film,portrait,zoom,video,settings
```

No keyword repeats a word already in the name or subtitle. `film` replaces `raw` so the
listing does not claim RAW capture, which ProTune does not do. `shutter`, `iso` and `color`
live in the subtitle; `camera` lives in the name. `video` is a keyword now that the subtitle
no longer carries it.

## Description (4000)
```
Better photos and video from your iPhone, with real camera settings instead of filters — all tuned on-device with no cloud upload required.

ProTune 2.0 is a pro camera that sets the shot for you. Tap Auto Optimize and it reads the scene, picks a photo recipe, and writes real capture dials on your iPhone: exposure, shutter, ISO and white balance. New in 2.0, it also sets explicit hue, saturation and luminosity (HSL) grading, so color is tuned for the scene too.

AUTO OPTIMIZE, ON YOUR IPHONE
• Shutter and exposure
• ISO
• EV bias
• White balance (temperature and tint)
• Focus and zoom, when the scene calls for it
• Hue, saturation and luminosity grading, applied to the live finder and the saved photo
Teach Mode ("Why this?") shows which recipe was chosen, which dials moved, and why.

VIDEO MODE
Switch from Photo to Video and record with the same ProTune camera settings. Shutter, ISO, EV, white balance, focus, zoom and lens carry over from Auto Optimize, a recipe, or your manual dials. Your active Creative Look is baked into the saved clip. Tap the red record button to start, tap again to stop.

A CLEANER PRO CAMERA
• Photo/Video toggle right beside the shutter
• Creative Looks rail with live capture grades like Golden Hour, Mono Ink, Teal & Orange, Moody Film and Film Grain
• Pinch the live finder to zoom
• Scene prompt: describe the scene by typing or dictating it
• Manual dials, including HSL, when you want to take over

PRESETS AND SELFIES
Ten core photo recipes cover classic field technique: leading lines, minimalism, sharp focus, portrait background blur, front-to-back sharpness, motion blur, panning, low angles and HDR. The front-camera Selfie pack adds Natural Light, Soft Glow, Studio Crisp, Low Light and Portrait Blur, with face-tuned Auto Optimize for self-portraits.

EDIT AFTER YOU SHOOT
The Edit tab opens a built-in photo editor. Start from your latest photo or import one from your library, then tap a suggestion like Brighten, Black and white, More vivid, Warmer look, Add text, Square or Vertical, or describe the edit. Crop, rotate, adjust color and add text, then save. Edits are saved as a new photo, and your original stays in your library. Editing works on photos, not videos.

EVERY SHOT REMEMBERS HOW IT WAS MADE
Saved photos carry ProTune Capture Metadata: the camera settings and optimizations behind the shot, including ISO, shutter, EV, white balance, zoom, lens, the recipe, the Creative Look and the HSL grade, plus a "Taken with ProTune" marker.

REAL DIALS, NOT FILTERS
Creative Looks are capture grades you see live in the viewfinder, with intensity you control. No beauty filters. No sky replacement.

FREE PEEK AND PRO
• Free Peek: live viewfinder, recipes, and a daily Auto Optimize allowance
• AI Camera Pro: unlimited Auto Optimize, manual dials, full Teach Mode and interactive field checklists
$7.99/month or $59.99/year with a 7-day free trial. Subscriptions via Apple In-App Purchase.
Terms of Use (EULA): https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
Privacy Policy: https://photo.grepawk.com/privacy
```

## What's New
```
ProTune 2.0 is a big update: Auto Optimize now grades color, the camera shoots video, and there's a built-in editor.

• Auto Optimize color grading. One tap now sets explicit hue, saturation and luminosity for the scene, alongside exposure, shutter, ISO and white balance. The H / S / L readout shows what moved, and you can adjust each value yourself.
• Video mode. Switch to Video and record with your ProTune camera settings: shutter, ISO, EV, white balance, focus, zoom and lens. Your Creative Look is baked into the saved clip.
• A cleaner camera. Photo/Video now sits beside the shutter with bigger tap targets, so mode taps no longer land as focus taps. The finder is less crowded, and only the HSL values that changed are shown.
• Pinch to zoom on the live finder, like the stock Camera app.
• New Edit tab. Open the built-in photo editor from the tab bar, edit your latest photo, or import one from Photos. Tap a suggestion or describe the edit, then save a new copy while your original stays put.
• ProTune Capture Metadata. Saved photos now carry the camera settings and optimizations that produced them, plus a "Taken with ProTune" marker.
• Faster first Auto Optimize. Vision warms up when the camera starts.
• Night photo fixes. Better night exposure, and less washout in dark scenes.

Thanks for shooting with ProTune.
```

## Support URL
```
https://photo.grepawk.com/support
```

## Marketing URL
```
https://photo.grepawk.com
```

## Privacy Policy URL
```
https://photo.grepawk.com/privacy
```

## Copyright
```
2026 Yisheng Jiang
```

## Categories
- Primary: `PHOTO_AND_VIDEO`
- Secondary: `EDUCATION`

## TestFlight: What to Test
```
Point at a scene and tap Auto Optimize: the app should pick a photo recipe and apply shutter, ISO, EV, white balance, HSL, focus and zoom to the live viewfinder. Switch to Video and record a short clip. Open the Edit tab and try a photo edit. Try Teach Mode ("Why this?") after a run, pinch to zoom, and the Creative Looks. Free Peek includes a daily Auto Optimize allowance. Please report wrong recipe picks or dials that don't stick.
```

## URLs: publishing status
Support/privacy/marketing URLs confirmed live in App Store Connect 2026-09-30
(`https://photo.grepawk.com[/support|/privacy]`) — the earlier grepawk.com/photo-recipes/*.html
guesses were wrong and have been replaced.

## App Privacy
Camera and photo library access are used for capture and Auto Optimize. Confirm the privacy
nutrition label in the App Store Connect web UI (the public ASC API has no endpoint for it).

## Screenshots
ProTune 2.0 iPhone frames live in `screenshots/en-US/` and are the files
`scripts/asc/upload_photo_recipes_listing.py` reads. Order: 01 hero, 02 Auto Optimize + HSL,
03 Creative Looks, 04 Video mode, 05 Edit tab. These frames composite Yisheng's own
photographs into the real 2.0 UI. Dial values on slide 2 are illustrative example values.
The previous iPad frames stay until a 2.0 iPad set is added. Do not run a listing upload
or App Store submit until the owner is ready.

Apple has no `APP_IPHONE_69` display type. The 6.9" 1320 × 2868 set uploads into
`APP_IPHONE_67`. The 6.7" 1290 × 2796 set is the accepted alternate for that same slot and
is kept in-repo, but the upload script does not send it, so the large-display carousel is
not filled twice.

| ASC display type | Size | Files |
|---|---|---|
| `APP_IPHONE_67` (6.9" iPhone, uploaded) | 1320 × 2868 | `screenshots/en-US/iphone-69-0{1-5}-*.png` |
| 6.7" alternate for `APP_IPHONE_67` (not uploaded) | 1290 × 2796 | `screenshots/en-US/iphone-67-0{1-5}-*.png` |
| `APP_IPHONE_65` (6.5" iPhone) | 1242 × 2688 | `screenshots/en-US/iphone-65-0{1-5}-*.png` |
| `APP_IPAD_PRO_3GEN_129` (13" iPad) | 2064 × 2752 | `screenshots/en-US/ipad-13-0{1-5}-*.png` |

The older sets under `assets/app-store/screenshots/` (build16 HTML mocks, 6.7"/6.1") are
superseded for ASC upload. Keep them for reference until after upload.
