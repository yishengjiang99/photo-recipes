import CoreImage
import UIKit
import XCTest
@testable import PhotoRecipes

/// Explicit Auto Optimize HSL: planner picks, clamp/identity, still bake,
/// and session reset. Live finder feel still needs a device.
final class ColorGradeTests: XCTestCase {

    // MARK: - Model

    func testIdentity_isNoOp() {
        XCTAssertTrue(ColorGrade.identity.isIdentity)
        XCTAssertEqual(ColorGrade.identity.finderLabel, "H +0°  S +0  L +0")
        XCTAssertFalse(ColorGrade(hueDegrees: 3, saturation: 1, luminosity: 0).isIdentity)
    }

    func testClamp_userAndAutoRanges() {
        let wild = ColorGrade(hueDegrees: 90, saturation: 3, luminosity: 1)
        let user = wild.clamped()
        XCTAssertEqual(user.hueDegrees, 30)
        XCTAssertEqual(user.saturation, 1.50)
        XCTAssertEqual(user.luminosity, 0.25)
        let auto = wild.clamped(toAuto: true)
        XCTAssertEqual(auto.hueDegrees, 8)
        XCTAssertEqual(auto.saturation, 1.18)
        XCTAssertEqual(auto.luminosity, 0.08)
    }

    func testDiffers_countsARealDialMove() {
        let base = ColorGrade(hueDegrees: 2, saturation: 1.08, luminosity: 0.03)
        XCTAssertFalse(base.differs(from: base))
        XCTAssertTrue(ColorGrade(hueDegrees: 4, saturation: 1.08, luminosity: 0.03).differs(from: base))
        XCTAssertTrue(ColorGrade(hueDegrees: 2, saturation: 1.12, luminosity: 0.03).differs(from: base))
        XCTAssertTrue(ColorGrade(hueDegrees: 2, saturation: 1.08, luminosity: 0.05).differs(from: base))
    }

    // MARK: - Planner

    func testPlanner_defaultScene_staysNearIdentityAndInsideAutoRange() {
        let grade = ColorGradePlanner.plan(features: SceneFeatures())
        XCTAssertEqual(grade, grade.clamped(toAuto: true))
        XCTAssertGreaterThanOrEqual(grade.saturation, ColorGrade.autoSaturationRange.lowerBound)
        XCTAssertLessThanOrEqual(grade.saturation, ColorGrade.autoSaturationRange.upperBound)
    }

    func testPlanner_food_raisesSaturation() {
        var features = SceneFeatures()
        features.semanticGroups = [.food: 0.9]
        let grade = ColorGradePlanner.plan(features: features)
        XCTAssertGreaterThan(grade.saturation, 1.05)
        XCTAssertEqual(grade.hueDegrees, 0, accuracy: 0.01)
    }

    func testPlanner_night_lowersSaturation() {
        var features = SceneFeatures()
        features.semanticGroups = [.nightOrLights: 0.8]
        let grade = ColorGradePlanner.plan(features: features)
        XCTAssertLessThan(grade.saturation, 1.0)
    }

    func testPlanner_face_staysConservative() {
        var features = SceneFeatures()
        features.subjectKind = .face
        features.faceCount = 1
        features.semanticGroups = [.food: 0.9]
        features.warmBias = -0.2
        features.shadowCrushFraction = 0.2
        let grade = ColorGradePlanner.plan(features: features)
        XCTAssertEqual(grade.hueDegrees, 0, accuracy: 0.01, "faces keep hue at identity")
        XCTAssertLessThan(abs(grade.saturation - 1), 0.04)
        XCTAssertLessThan(abs(grade.luminosity), 0.04)
    }

    func testPlanner_coolCast_nudgesHueWarm() {
        var features = SceneFeatures()
        features.warmBias = -0.2
        let grade = ColorGradePlanner.plan(features: features)
        XCTAssertGreaterThan(grade.hueDegrees, 0)
    }

    func testPlanner_crushedShadows_liftsLuminosity() {
        var features = SceneFeatures()
        features.shadowCrushFraction = 0.2
        features.highlightClipFraction = 0.01
        let grade = ColorGradePlanner.plan(features: features)
        XCTAssertGreaterThan(grade.luminosity, 0)
    }

    func testPlanner_clippedHighlights_lowersLuminosity() {
        var features = SceneFeatures()
        features.highlightClipFraction = 0.12
        let grade = ColorGradePlanner.plan(features: features)
        XCTAssertLessThan(grade.luminosity, 0)
    }

    func testPlanner_night_crushedShadows_noLuminosityLift() {
        // The Dec 25 Strip failure: a night scene with crushed shadows used
        // to stack +0.04 (crush) + 0.03 (low EV) of additive brightness,
        // lifting the black point to gray. Night must get no positive lift.
        var features = SceneFeatures()
        features.semanticGroups = [.nightOrLights: 0.8]
        features.shadowCrushFraction = 0.2
        features.highlightClipFraction = 0.01
        features.sceneEV100 = 3
        let grade = ColorGradePlanner.plan(features: features)
        XCTAssertEqual(grade.luminosity, 0, accuracy: 0.001)
    }

    func testPlanner_darkScene_noLuminosityLift() {
        var features = SceneFeatures()
        features.shadowCrushFraction = 0.2
        features.highlightClipFraction = 0.01
        features.sceneEV100 = 4
        let grade = ColorGradePlanner.plan(features: features)
        XCTAssertEqual(grade.luminosity, 0, accuracy: 0.001)
    }

    func testPlanner_duskScene_partialLuminosityLift() {
        // EV100 6 sits halfway through the 5…7 fade: half the daylight lift.
        var features = SceneFeatures()
        features.shadowCrushFraction = 0.2
        features.highlightClipFraction = 0.01
        features.sceneEV100 = 6
        let grade = ColorGradePlanner.plan(features: features)
        XCTAssertEqual(grade.luminosity, 0.02, accuracy: 0.001)
    }

    func testPlanner_brightScene_keepsLuminosityLift() {
        var features = SceneFeatures()
        features.shadowCrushFraction = 0.2
        features.highlightClipFraction = 0.01
        features.sceneEV100 = 9
        let grade = ColorGradePlanner.plan(features: features)
        XCTAssertEqual(grade.luminosity, 0.04, accuracy: 0.001)
    }

    func testPlanner_night_clippedHighlights_stillLowersLuminosity() {
        // The fade gates only the positive lift; the highlight protection
        // (blown neon) must survive at night.
        var features = SceneFeatures()
        features.semanticGroups = [.nightOrLights: 0.8]
        features.highlightClipFraction = 0.12
        features.sceneEV100 = 3
        let grade = ColorGradePlanner.plan(features: features)
        XCTAssertLessThan(grade.luminosity, 0)
    }

    // MARK: - Engine

    func testEngine_identityBake_returnsOriginalBytes() {
        let jpeg = solidJPEG(r: 0.8, g: 0.2, b: 0.2)
        let out = ColorGradeEngine.shared.bakeJPEG(jpeg, grade: .identity)
        XCTAssertEqual(out, jpeg)
    }

    func testEngine_desaturate_movesPixelsTowardGray() throws {
        let jpeg = solidJPEG(r: 0.9, g: 0.15, b: 0.1)
        let graded = ColorGradeEngine.shared.bakeJPEG(
            jpeg, grade: ColorGrade(hueDegrees: 0, saturation: 0.5, luminosity: 0))
        XCTAssertNotEqual(graded, jpeg)
        let before = try averageRGB(jpeg)
        let after = try averageRGB(graded)
        let beforeSpread = abs(before.r - before.g) + abs(before.g - before.b)
        let afterSpread = abs(after.r - after.g) + abs(after.g - after.b)
        XCTAssertLessThan(afterSpread, beforeSpread)
    }

    func testEngine_luminosityLift_brightens() throws {
        let jpeg = solidJPEG(r: 0.25, g: 0.25, b: 0.25)
        let graded = ColorGradeEngine.shared.bakeJPEG(
            jpeg, grade: ColorGrade(hueDegrees: 0, saturation: 1, luminosity: 0.12))
        let before = try averageRGB(jpeg)
        let after = try averageRGB(graded)
        XCTAssertGreaterThan(after.r + after.g + after.b, before.r + before.g + before.b)
    }

    func testBakeOffMain_appliesGradeAfterLook() async {
        let jpeg = solidJPEG(r: 0.4, g: 0.4, b: 0.4)
        let grade = ColorGrade(hueDegrees: 0, saturation: 1, luminosity: 0.1)
        let gradedOnly = await CameraSession.bakeOffMain(jpeg, look: nil, grade: grade)
        XCTAssertNotEqual(gradedOnly, jpeg)
        let identity = await CameraSession.bakeOffMain(
            jpeg, look: CreativeLook(id: "warmGlow", intensity: 0), grade: .identity)
        XCTAssertEqual(identity, jpeg)
    }

    // MARK: - Session

    @MainActor
    func testSession_setAndClearColorGrade() {
        let session = CameraSession()
        XCTAssertEqual(session.colorGrade, .identity)
        session.setColorGrade(ColorGrade(hueDegrees: 40, saturation: 1.1, luminosity: 0.02), owner: .auto)
        XCTAssertEqual(session.colorGrade.hueDegrees, 30, "user/session clamp")
        XCTAssertEqual(session.colorGradeOwner, .auto)
        session.setColorGradeChannel(saturation: 1.2)
        XCTAssertEqual(session.colorGrade.saturation, 1.2, accuracy: 0.001)
        XCTAssertEqual(session.colorGradeOwner, .user)
        session.clearColorGrade()
        XCTAssertEqual(session.colorGrade, .identity)
        XCTAssertNil(session.colorGradeOwner)
        XCTAssertNil(session.gradedPreviewImage)
    }

    @MainActor
    func testResetToAgent_restoresAutoOptimizeGrade() {
        let session = CameraSession()
        let optimizer = AutoOptimizeController()
        let agent = ColorGrade(hueDegrees: 3, saturation: 1.08, luminosity: 0.03)
        optimizer.agentColorGrade = agent
        optimizer.chosenRecipeId = nil
        session.setColorGrade(ColorGrade(hueDegrees: -6, saturation: 0.9, luminosity: -0.04), owner: .user)
        optimizer.agentBaseline = AutoOptimizeController.SettingsSnapshot(
            mode: "Auto", aperture: nil, shutter: "1/60", iso: "100", ev: "+0.0", wb: "Auto", focus: "Cont.")
        optimizer.resetToAgent(session: session)
        XCTAssertEqual(session.colorGrade.hueDegrees, 3, accuracy: 0.01)
        XCTAssertEqual(session.colorGrade.saturation, 1.08, accuracy: 0.001)
        XCTAssertEqual(session.colorGradeOwner, .auto)
        XCTAssertFalse(optimizer.isDirtyOverride)
    }

    // MARK: - Helpers

    private func solidJPEG(r: CGFloat, g: CGFloat, b: CGFloat) -> Data {
        let size = CGSize(width: 32, height: 24)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            UIColor(red: r, green: g, blue: b, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        return image.jpegData(compressionQuality: 0.95)!
    }

    private func averageRGB(_ data: Data) throws -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let image = try XCTUnwrap(UIImage(data: data))
        let cg = try XCTUnwrap(image.cgImage)
        let ci = CIImage(cgImage: cg)
        let avg = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: ci,
            kCIInputExtentKey: CIVector(cgRect: ci.extent),
        ])!.outputImage!
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext().render(
            avg, toBitmap: &pixel, rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return (CGFloat(pixel[0]) / 255, CGFloat(pixel[1]) / 255, CGFloat(pixel[2]) / 255)
    }
}
