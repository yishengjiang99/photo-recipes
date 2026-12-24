import CoreGraphics
import XCTest
@testable import PhotoRecipes

/// Finder chrome: Photo/Video hit targets, tap-to-focus exclusion against the
/// measured bottom overlay, and HSL / look chip stacking.
final class FinderChromeLayoutTests: XCTestCase {

    /// iPhone 15 / 16 portrait with a tall bottom overlay: scene field, Also try,
    /// Settings applied, shutter, and the Photo/Video switch.
    private let phoneHeight: CGFloat = 852
    private let safeBottom: CGFloat = 34
    /// Old shutter-only scrim that `handleFinderTap` used as the focus floor.
    private var oldBottomScrim: CGFloat { 136 + safeBottom }
    /// Measured chrome after the scene field, Also try, and banners stack up.
    private let measuredBottomChrome: CGFloat = 280

    func testMediaModeHitTargetMeetsHIGMinimum() {
        XCTAssertGreaterThanOrEqual(FinderChromeLayout.mediaModeMinHit, 44)
    }

    func testBottomChromeHeight_prefersMeasuredOverlay() {
        XCTAssertEqual(
            FinderChromeLayout.bottomChromeHeight(measured: 280, fallback: oldBottomScrim),
            280
        )
        XCTAssertEqual(
            FinderChromeLayout.bottomChromeHeight(measured: 0, fallback: oldBottomScrim),
            oldBottomScrim
        )
    }

    func testFocusTap_oldScrimLetsPhotoVideoMissesThrough() {
        // Photo/Video sat ~190 pt above the bottom of an 852 pt phone — above
        // the old 170 pt shutter scrim, so a miss focused the finder.
        let pickerY = phoneHeight - 190
        XCTAssertGreaterThan(pickerY, 64 + 59, "still below the top chrome estimate")
        XCTAssertLessThan(
            pickerY,
            phoneHeight - oldBottomScrim,
            "the old shutter-only floor treated the Photo/Video row as finder"
        )
    }

    func testFocusTap_measuredChromeIgnoresPhotoVideoRow() {
        let pickerY = phoneHeight - 190
        XCTAssertFalse(
            FinderChromeLayout.allowsFocusTap(
                y: pickerY,
                viewHeight: phoneHeight,
                topChrome: 160,
                bottomChrome: measuredBottomChrome,
                keyboardPad: 0
            ),
            "a miss on Photo/Video must not tap-to-focus"
        )
    }

    func testFocusTap_centerFinderStillFocuses() {
        XCTAssertTrue(
            FinderChromeLayout.allowsFocusTap(
                y: phoneHeight / 2,
                viewHeight: phoneHeight,
                topChrome: 160,
                bottomChrome: measuredBottomChrome,
                keyboardPad: 0
            )
        )
    }

    func testFocusTap_topChromeAndKeyboardPadAreExcluded() {
        XCTAssertFalse(
            FinderChromeLayout.allowsFocusTap(
                y: 80,
                viewHeight: phoneHeight,
                topChrome: 160,
                bottomChrome: measuredBottomChrome,
                keyboardPad: 0
            )
        )
        XCTAssertFalse(
            FinderChromeLayout.allowsFocusTap(
                y: phoneHeight - measuredBottomChrome - 120,
                viewHeight: phoneHeight,
                topChrome: 160,
                bottomChrome: measuredBottomChrome,
                keyboardPad: 300
            )
        )
    }

    func testSceneKeyboardActive_hidesRailFromAnySignal() {
        XCTAssertTrue(FinderChromeLayout.sceneKeyboardActive(fieldFocused: true, keyboardVisible: false, keyboardHeight: 0))
        XCTAssertTrue(FinderChromeLayout.sceneKeyboardActive(fieldFocused: false, keyboardVisible: true, keyboardHeight: 0))
        XCTAssertTrue(FinderChromeLayout.sceneKeyboardActive(fieldFocused: false, keyboardVisible: false, keyboardHeight: 320))
        XCTAssertFalse(FinderChromeLayout.sceneKeyboardActive(fieldFocused: false, keyboardVisible: false, keyboardHeight: 0))
    }

    func testKeyboardLift_usesFrameThenFallback() {
        XCTAssertEqual(FinderChromeLayout.keyboardLift(keyboardHeight: 336, safeBottom: 34, keyboardActive: true), 302)
        XCTAssertEqual(FinderChromeLayout.keyboardLift(keyboardHeight: 0, safeBottom: 34, keyboardActive: true), 336)
        XCTAssertEqual(FinderChromeLayout.keyboardLift(keyboardHeight: 0, safeBottom: 34, keyboardActive: false), 0)
    }

    func testShutterRow_photoVideoSitsLeftOfShutterAndFitsPhoneWidths() {
        XCTAssertTrue(FinderChromeLayout.mediaModeSitsLeftOfShutter)
        XCTAssertGreaterThanOrEqual(FinderChromeLayout.mediaModeMinHit, 44)
        XCTAssertGreaterThanOrEqual(FinderChromeLayout.mediaModeInlineWidth / 2, 44)
        for width: CGFloat in [320, 375, 393, 430] {
            // Matches CameraView.isCompactChrome for a tall phone: compact at 375 and below.
            let compact = width <= 375
            XCTAssertTrue(
                FinderChromeLayout.shutterRowFits(width: width, compact: compact),
                "Photo/Video, thumbnail, shutter, and Optimize must fit on \(width) pt"
            )
        }
    }

    func testShutterRow_staysBelowTheDrawerHandle() {
        // Side chrome ends above the measured bottom chrome, so the left drawer
        // handle cannot cover the Photo/Video control in the shutter row.
        let bottomChrome: CGFloat = 240
        let handleBandBottom = phoneHeight - FinderChromeLayout.sideChromeBottomClearance(bottomChrome: bottomChrome)
        let shutterRowTop = phoneHeight - bottomChrome
        XCTAssertLessThanOrEqual(handleBandBottom, shutterRowTop)
    }

    func testDrawerHandle_liftsWithTheKeyboardSoItClearsTheThumbnail() {
        let bottomChrome: CGFloat = 240
        let keyboardPad: CGFloat = 302
        let liftedChromeTop = phoneHeight - bottomChrome - keyboardPad
        let handleBandBottom = phoneHeight - FinderChromeLayout.sideChromeBottomClearance(
            bottomChrome: bottomChrome,
            keyboardPad: keyboardPad
        )
        XCTAssertLessThanOrEqual(
            handleBandBottom,
            liftedChromeTop,
            "the drawer handle must stay above the keyboard-lifted thumbnail"
        )
        let unliftedBandBottom = phoneHeight - FinderChromeLayout.sideChromeBottomClearance(bottomChrome: bottomChrome)
        XCTAssertGreaterThan(
            unliftedBandBottom,
            liftedChromeTop,
            "ignoring the keyboard pad leaves the handle inside the lifted chrome"
        )
    }

    func testHSLAndLookChip_stackOnPhoneWidths() {
        XCTAssertTrue(FinderChromeLayout.stacksHSLAndLook(width: 393, hasHSL: true, hasLook: true))
        XCTAssertTrue(FinderChromeLayout.stacksHSLAndLook(width: 375, hasHSL: true, hasLook: true))
        XCTAssertFalse(FinderChromeLayout.stacksHSLAndLook(width: 393, hasHSL: true, hasLook: false))
        XCTAssertFalse(FinderChromeLayout.stacksHSLAndLook(width: 393, hasHSL: false, hasLook: true))
        XCTAssertFalse(FinderChromeLayout.stacksHSLAndLook(width: 744, hasHSL: true, hasLook: true))
    }
}
