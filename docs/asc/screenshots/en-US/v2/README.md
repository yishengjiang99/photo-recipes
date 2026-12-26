# ProTune 2.0 App Store screenshots (slots)

**Status:** empty on purpose. Rendered 2.0 PNGs will land here in a follow-up on this branch.
Do not upload listing screenshots to App Store Connect until these files exist.

Drop RGB PNGs (no alpha) using the repo's existing `iphone-69-0N-*.png` naming:

| Folder | Device | Pixels | ASC display type |
|---|---|---|---|
| `iphone-69/` | 6.9" iPhone | 1320 × 2868 | `APP_IPHONE_67` |
| `iphone-67/` | 6.7" iPhone | 1290 × 2796 | `APP_IPHONE_67` (accepted alternate) |
| `iphone-65/` | 6.5" iPhone | 1284 × 2778 | `APP_IPHONE_65` |

Use at least 5 frames per size, numbered `01` … in store order.

The current upload script still reads `docs/asc/screenshots/en-US/iphone-69-*.png` and
`ipad-13-*.png`. After the 2.0 frames land, copy the 6.9" set into that listing folder
(replacing the previous `iphone-69-*.png` files) before running
`ASC Photo Recipes upload listing`. Keep the previous iPad frames unless a 2.0 iPad set is
added.

Do not run any App Store Connect upload or submit workflow from this placeholder.
