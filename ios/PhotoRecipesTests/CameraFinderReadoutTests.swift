import XCTest
@testable import PhotoRecipes

/// Camera finder readouts: drop before→after lines that did not change, and
/// keep the HSL chip to channels that actually moved.
final class CameraFinderReadoutTests: XCTestCase {

    func testMeaningfulDiffs_dropsSaturationZeroToZero() {
        let lines = [
            diff("Saturation", before: "+0", after: "+0"),
            diff("ISO", before: "100", after: "200"),
        ]
        let shown = CameraFinderReadout.meaningfulDiffs(lines)
        XCTAssertEqual(shown.map(\.label), ["ISO"])
        XCTAssertEqual(shown.first?.before, "100")
        XCTAssertEqual(shown.first?.after, "200")
    }

    func testMeaningfulDiffs_dropsEveryUnchangedDial() {
        let lines = [
            diff("Hue", before: "+0°", after: "+0°"),
            diff("Saturation", before: "+0", after: "+0"),
            diff("Luminosity", before: "+0", after: "+0"),
            diff("EV", before: "0", after: "0"),
            diff("Shutter", before: "1/120", after: "1/60"),
        ]
        XCTAssertEqual(CameraFinderReadout.meaningfulDiffs(lines).map(\.label), ["Shutter"])
    }

    func testMeaningfulDiffs_keepsARealSaturationChange() {
        let lines = [diff("Saturation", before: "+0", after: "+8")]
        let shown = CameraFinderReadout.meaningfulDiffs(lines)
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown[0].after, "+8")
    }

    func testColorGradeDiffs_omitsIdentityChannels() {
        let grade = ColorGrade(hueDegrees: 3, saturation: 1, luminosity: 0)
        let lines = CameraFinderReadout.colorGradeDiffs(grade)
        XCTAssertEqual(lines.map(\.label), ["Hue"])
        XCTAssertEqual(lines[0].before, ColorGrade.identity.hueLabel)
        XCTAssertEqual(lines[0].after, grade.hueLabel)
        XCTAssertFalse(lines.contains { $0.label == "Saturation" && $0.before == $0.after })
    }

    func testColorGradeDiffs_identityGradePrintsNothing() {
        XCTAssertTrue(CameraFinderReadout.colorGradeDiffs(.identity).isEmpty)
    }

    func testCompactHSLLabel_omitsZeroChannels() {
        XCTAssertNil(CameraFinderReadout.compactHSLLabel(.identity))
        XCTAssertEqual(
            CameraFinderReadout.compactHSLLabel(ColorGrade(hueDegrees: 3, saturation: 1.08, luminosity: 0)),
            "H +3°  S +8"
        )
        XCTAssertEqual(
            CameraFinderReadout.compactHSLLabel(ColorGrade(hueDegrees: 0, saturation: 1, luminosity: 0.04)),
            "L +4"
        )
    }

    private func diff(_ label: String, before: String, after: String) -> AutoOptimizeController.DiffLine {
        .init(label: label, before: before, after: after, clamped: false, tier: .core)
    }
}
