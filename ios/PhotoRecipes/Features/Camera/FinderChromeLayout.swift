import CoreGraphics

/// Pure geometry for the Camera tab finder chrome: Photo/Video hit targets,
/// tap-to-focus exclusion, and whether the HSL readout and look chip share a row.
/// Kept free of SwiftUI so the overlap and missed-tap rules are unit-tested.
enum FinderChromeLayout {
    /// Apple HIG minimum control size. Photo/Video used to be text-only labels
    /// whose hit box was the glyph bounds, so a near-miss fell through to the finder.
    static let mediaModeMinHit: CGFloat = 44
    /// Extra gap above the measured bottom chrome so a tap on the chrome edge
    /// never becomes tap-to-focus.
    static let focusGap: CGFloat = 8
    /// Phone widths cannot fit the HSL pill and a suggested-look chip (Apply /
    /// Dismiss) on one row without wrapping the look actions.
    static let stackChipsBelowWidth: CGFloat = 500

    /// Height used to keep focus taps, the look rail, and banners out of the
    /// bottom chrome. Prefers the measured overlay; falls back to the old
    /// shutter-only estimate before the first layout pass.
    static func bottomChromeHeight(measured: CGFloat, fallback: CGFloat) -> CGFloat {
        max(measured, fallback)
    }

    /// Top chrome used for the same exclusion. The fixed estimate only covers
    /// the flash row; HSL + look chips sit below that.
    static func topChromeHeight(measured: CGFloat, fallback: CGFloat) -> CGFloat {
        max(measured, fallback)
    }

    /// True when a finder tap may set focus. Taps inside the measured top or
    /// bottom chrome — including the Photo/Video switch — are ignored.
    static func allowsFocusTap(
        y: CGFloat,
        viewHeight: CGFloat,
        topChrome: CGFloat,
        bottomChrome: CGFloat,
        keyboardPad: CGFloat
    ) -> Bool {
        let top = topChrome
        let bottom = viewHeight - bottomChrome - keyboardPad - focusGap
        return y > top && y < bottom
    }

    /// Stack the HSL readout above the look chip on phone widths so Apply and
    /// Dismiss stay on one line.
    static func stacksHSLAndLook(width: CGFloat, hasHSL: Bool, hasLook: Bool) -> Bool {
        hasHSL && hasLook && width < stackChipsBelowWidth
    }

    /// Keyboard is active when the scene field is focused or the keyboard still
    /// covers the finder. Used to hide the look rail and lift the bottom chrome.
    static func sceneKeyboardActive(
        fieldFocused: Bool,
        keyboardVisible: Bool,
        keyboardHeight: CGFloat
    ) -> Bool {
        fieldFocused || keyboardVisible || keyboardHeight > 0
    }

    /// Bottom pad that keeps finder controls above the keyboard.
    static func keyboardLift(
        keyboardHeight: CGFloat,
        safeBottom: CGFloat,
        keyboardActive: Bool,
        fallback: CGFloat = 336
    ) -> CGFloat {
        if keyboardHeight > 0 { return max(0, keyboardHeight - safeBottom) }
        if keyboardActive { return fallback }
        return 0
    }
}
