import UserNotifications
import XCTest
@testable import PhotoRecipes

/// Permission prompt gating: ask after first value, catch up existing installs
/// that were never asked, never prompt on cold open / onboarding.
final class PushPermissionGateTests: XCTestCase {
    private func prompt(
        onboarding: Bool = true,
        capture: Bool = false,
        autoOptimize: Bool = false,
        didAsk: Bool = false,
        status: UNAuthorizationStatus = .notDetermined
    ) -> Bool {
        PushNotificationManager.shouldPromptForPushPermission(
            onboardingComplete: onboarding,
            hasCompletedFirstCapture: capture,
            hasCompletedFirstAutoOptimize: autoOptimize,
            didAsk: didAsk,
            status: status
        )
    }

    private func catchUp(
        onboarding: Bool = true,
        capture: Bool = false,
        autoOptimize: Bool = false,
        didAsk: Bool = false
    ) -> Bool {
        PushNotificationManager.shouldCatchUpPushPermissionOnLaunch(
            onboardingComplete: onboarding,
            hasCompletedFirstCapture: capture,
            hasCompletedFirstAutoOptimize: autoOptimize,
            didAsk: didAsk
        )
    }

    func testNoPromptOnColdOpenBeforeValue() {
        XCTAssertFalse(prompt())
        XCTAssertFalse(catchUp())
    }

    func testNoPromptDuringOnboardingEvenAfterValue() {
        XCTAssertFalse(prompt(onboarding: false, autoOptimize: true))
        XCTAssertFalse(prompt(onboarding: false, capture: true))
        XCTAssertFalse(catchUp(onboarding: false, autoOptimize: true))
    }

    func testPromptAfterFirstAutoOptimizeOrCapture() {
        XCTAssertTrue(prompt(autoOptimize: true))
        XCTAssertTrue(prompt(capture: true))
        XCTAssertTrue(prompt(capture: true, autoOptimize: true))
    }

    func testNoRepromptAfterAskOrDeterminedStatus() {
        XCTAssertFalse(prompt(autoOptimize: true, didAsk: true))
        XCTAssertFalse(prompt(autoOptimize: true, status: .authorized))
        XCTAssertFalse(prompt(autoOptimize: true, status: .denied))
        XCTAssertFalse(prompt(autoOptimize: true, status: .provisional))
    }

    func testCatchUpExistingInstallThatWasNeverAsked() {
        // TestFlight install: already ran Auto Optimize, requestAuthorization never ran.
        XCTAssertTrue(catchUp(autoOptimize: true))
        XCTAssertTrue(catchUp(capture: true))
        XCTAssertFalse(catchUp(autoOptimize: true, didAsk: true))
        XCTAssertFalse(catchUp())
    }

    func testLaunchForceUploadsEvenWhenFingerprintMatches() {
        let token = String(repeating: "ef", count: 32)
        let fingerprint = PushNotificationManager.registerFingerprint(
            token: token, environment: "production", appVersion: "2.0 (107)", anonId: "D12B7EF9")
        XCTAssertFalse(PushNotificationManager.shouldUploadToken(
            current: fingerprint, lastFingerprint: fingerprint, lastOk: true, force: false))
        XCTAssertTrue(PushNotificationManager.shouldUploadToken(
            current: fingerprint, lastFingerprint: fingerprint, lastOk: true, force: true))
    }
}
