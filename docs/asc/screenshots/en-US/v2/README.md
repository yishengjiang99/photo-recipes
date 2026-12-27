# ProTune 2.0 App Store screenshots

The rendered 2.0 iPhone frames are in the listing folder. These composites place
Yisheng's own photographs into the real 2.0 UI. Dial values on slide 2 are
illustrative example values.

| Files | Device | Pixels | ASC display type |
|---|---|---|---|
| `../iphone-69-0{1-5}-*.png` | 6.9" iPhone | 1320 × 2868 | `APP_IPHONE_67` (uploaded) |
| `../iphone-67-0{1-5}-*.png` | 6.7" iPhone | 1290 × 2796 | `APP_IPHONE_67` alternate (kept, not uploaded) |
| `../iphone-65-0{1-5}-*.png` | 6.5" iPhone | 1242 × 2688 | `APP_IPHONE_65` (uploaded) |

Order: `01-hero`, `02-auto-optimize-hsl`, `03-creative-looks`, `04-video-mode`, `05-edit-tab`.

`scripts/asc/upload_photo_recipes_listing.py` currently reads `iphone-69-*.png` for
`APP_IPHONE_67` and `iphone-65-*.png` for `APP_IPHONE_65`. It does not read
`iphone-67-*.png`, because Apple maps both 6.9" and 6.7" into the same
`APP_IPHONE_67` slot.

Do not run any App Store Connect upload or submit workflow until the owner is ready.
