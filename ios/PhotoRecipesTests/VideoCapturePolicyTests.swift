import XCTest
@testable import PhotoRecipes

@MainActor
final class VideoCapturePolicyTests: XCTestCase {

    func testDefaultMediaModeIsPhoto() {
        XCTAssertEqual(CameraSession().mediaMode, .photo)
        XCTAssertFalse(CameraSession().isRecording)
    }

    func testShutterAction_photoTakesStill_videoTogglesRecord() {
        XCTAssertEqual(VideoCapturePolicy.shutterAction(mode: .photo, isRecording: false), .takePhoto)
        XCTAssertEqual(VideoCapturePolicy.shutterAction(mode: .photo, isRecording: true), .takePhoto)
        XCTAssertEqual(VideoCapturePolicy.shutterAction(mode: .video, isRecording: false), .startRecording)
        XCTAssertEqual(VideoCapturePolicy.shutterAction(mode: .video, isRecording: true), .stopRecording)
    }

    func testCanBeginStopOnlyOnceWhileRecording() {
        XCTAssertTrue(VideoCapturePolicy.canBeginStop(isRecording: true, movieIsRecording: true, isFinishing: false))
        XCTAssertTrue(VideoCapturePolicy.canBeginStop(isRecording: true, movieIsRecording: false, isFinishing: false))
        XCTAssertFalse(VideoCapturePolicy.canBeginStop(isRecording: true, movieIsRecording: true, isFinishing: true))
        XCTAssertFalse(VideoCapturePolicy.canBeginStop(isRecording: false, movieIsRecording: false, isFinishing: false))
        XCTAssertFalse(VideoCapturePolicy.canBeginStop(isRecording: false, movieIsRecording: false, isFinishing: true))
    }

    func testStopRecordingWhenIdleThrows() async {
        let session = CameraSession()
        do {
            _ = try await session.stopRecording()
            XCTFail("idle stop must not invent a clip")
        } catch {
            XCTAssertEqual((error as? CameraSession.CamError)?.errorDescription,
                           CameraSession.CamError.recordingFailed.errorDescription)
        }
        XCTAssertNil(session.inFlightStopRecording)
        XCTAssertFalse(session.isFinishingRecording)
    }

    func testCannotSwitchOrFlipWhileRecordingOrFinishing() {
        XCTAssertTrue(VideoCapturePolicy.canSwitchMediaMode(isRecording: false, isFinishing: false))
        XCTAssertFalse(VideoCapturePolicy.canSwitchMediaMode(isRecording: true, isFinishing: false))
        XCTAssertFalse(VideoCapturePolicy.canSwitchMediaMode(isRecording: false, isFinishing: true))
        XCTAssertTrue(VideoCapturePolicy.canFlipCamera(isRecording: false, isFinishing: false))
        XCTAssertFalse(VideoCapturePolicy.canFlipCamera(isRecording: true, isFinishing: false))
        XCTAssertFalse(VideoCapturePolicy.canFlipCamera(isRecording: false, isFinishing: true))
    }

    func testVideoUsesTorchAndHighPreset() {
        XCTAssertFalse(VideoCapturePolicy.usesTorchInsteadOfFlash(.photo))
        XCTAssertTrue(VideoCapturePolicy.usesTorchInsteadOfFlash(.video))
        XCTAssertFalse(VideoCapturePolicy.usesHighSessionPreset(.photo))
        XCTAssertTrue(VideoCapturePolicy.usesHighSessionPreset(.video))
    }

    func testShutterClampsToFrameDuration() {
        XCTAssertEqual(VideoCapturePolicy.clampShutterForVideo(1.0 / 60, maxFrameDuration: 1.0 / 30), 1.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(VideoCapturePolicy.clampShutterForVideo(1.0 / 8, maxFrameDuration: 1.0 / 30), 1.0 / 30, accuracy: 1e-9)
        XCTAssertEqual(VideoCapturePolicy.clampShutterForVideo(2, maxFrameDuration: 1.0 / 24), 1.0 / 24, accuracy: 1e-9)
        XCTAssertEqual(VideoCapturePolicy.clampShutterForVideo(.nan, maxFrameDuration: 1.0 / 30), 1.0 / 30, accuracy: 1e-9)
        XCTAssertEqual(VideoCapturePolicy.clampShutterForVideo(1, maxFrameDuration: 0), 1.0 / 30, accuracy: 1e-9)
    }

    func testLookBakeRequiresKnownLookWithIntensity() {
        XCTAssertFalse(VideoCapturePolicy.shouldBakeLook(nil))
        XCTAssertFalse(VideoCapturePolicy.shouldBakeLook(CreativeLook(id: "coolBlue", intensity: 0)))
        XCTAssertFalse(VideoCapturePolicy.shouldBakeLook(CreativeLook(id: "notALook", intensity: 1)))
        XCTAssertTrue(VideoCapturePolicy.shouldBakeLook(CreativeLook(id: "coolBlue", intensity: 0.55)))
        XCTAssertTrue(VideoCapturePolicy.shouldBakeLook(CreativeLook(id: "selfieGlow")))
    }

    func testDurationFormat() {
        XCTAssertEqual(VideoCapturePolicy.formatDuration(0), "0:00")
        XCTAssertEqual(VideoCapturePolicy.formatDuration(7.9), "0:07")
        XCTAssertEqual(VideoCapturePolicy.formatDuration(65), "1:05")
        XCTAssertEqual(VideoCapturePolicy.formatDuration(-3), "0:00")
    }

    func testCarryOverListsStayDisjoint() {
        let carried = Set(VideoCapturePolicy.carriedLevers)
        let photoOnly = Set(VideoCapturePolicy.photoOnlyLevers)
        let guidance = Set(VideoCapturePolicy.guidanceOnlyLevers)
        XCTAssertTrue(carried.isDisjoint(with: photoOnly))
        XCTAssertTrue(carried.isDisjoint(with: guidance))
        XCTAssertTrue(photoOnly.isDisjoint(with: guidance))
        XCTAssertTrue(carried.contains("shutter"))
        XCTAssertTrue(carried.contains("creativeLook"))
        XCTAssertTrue(photoOnly.contains("flash"))
        XCTAssertTrue(guidance.contains("previewLUT"))
    }

    func testResetKeepsMediaMode() {
        let session = CameraSession()
        session.mediaMode = .video
        session.resetToDefaults(reason: "test")
        XCTAssertEqual(session.mediaMode, .video, "Reset camera keeps Photo/Video; it resets capture levers")
        XCTAssertEqual(session.captureMode, .auto)
    }

    func testPhotoCaptureRejectedInVideoMode() async {
        let session = CameraSession()
        session.mediaMode = .video
        do {
            _ = try await session.capturePhoto()
            XCTFail("still capture must stay on photo mode")
        } catch {
            XCTAssertEqual((error as? CameraSession.CamError)?.errorDescription,
                           CameraSession.CamError.videoModeStillCapture.errorDescription)
        }
    }
}
