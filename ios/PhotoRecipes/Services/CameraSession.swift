import AVFoundation
import UIKit
import Combine
import CoreImage
import CoreVideo
import ImageIO

@MainActor
final class CameraSession: NSObject, ObservableObject {
    enum AuthState { case notDetermined, authorized, denied, restricted }

    enum CaptureMode: String, CaseIterable, Identifiable {
        case auto, program, aperture, shutter, manual
        var id: String { rawValue }
        var shortLabel: String {
            switch self {
            case .auto: return "Auto"
            case .program: return "P"
            case .aperture: return "A"
            case .shutter: return "S"
            case .manual: return "M"
            }
        }
    }

    enum FlashCycle: String, CaseIterable {
        case off, on, auto
        var next: FlashCycle {
            switch self { case .off: return .on; case .on: return .auto; case .auto: return .off }
        }
        var icon: String {
            switch self {
            case .off: return "bolt.slash.fill"
            case .on: return "bolt.fill"
            case .auto: return "bolt.badge.automatic.fill"
            }
        }
        /// Short caption for on-finder toast (Off / On / Auto).
        var modeCaption: String {
            switch self {
            case .off: return "Off"
            case .on: return "On"
            case .auto: return "Auto"
            }
        }
        var av: AVCaptureDevice.FlashMode {
            switch self { case .off: return .off; case .on: return .on; case .auto: return .auto }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    let session = SimCamera.makeSession()
    #else
    let session = AVCaptureSession()
    #endif
    let queue = DispatchQueue(label: "photo-recipes.camera")
    /// Dedicated serial queue for live video-frame delivery — never the capture queue.
    let videoQueue = DispatchQueue(label: "photo-recipes.video-frames", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    let videoOutput = AVCaptureVideoDataOutput()
    /// Added only in video mode — movie recording is not supported on the `.photo` preset.
    let movieOutput = AVCaptureMovieFileOutput()
    var audioInput: AVCaptureDeviceInput?
    var movieContinuation: CheckedContinuation<URL, Error>?
    /// Shared in-flight stop so a second caller waits instead of replacing
    /// `movieContinuation` and leaking the first continuation.
    var inFlightStopRecording: Task<URL, Error>?
    /// True when the scene-probe video output had to leave the session so the
    /// movie output could join (some devices reject both at once).
    var videoDataOutputRemovedForMovie = false
    /// Latest viewfinder frame for silent probes. `nonisolated(unsafe)` is sound:
    /// every access is serialized on `videoQueue` (delegate runs on `videoQueue`,
    /// readers go through `videoQueue.sync`).
    private nonisolated(unsafe) var latestProbeFrame: (buffer: CVPixelBuffer, timestamp: CMTime)?
    var input: AVCaptureDeviceInput? {
        // Gravity-based (works with the portrait-locked UI and with Rotation
        // Lock on): tells each capture which way the phone is physically held.
        didSet { rotationCoordinator = input.map { AVCaptureDevice.RotationCoordinator(device: $0.device, previewLayer: nil) } }
    }
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var photoCont: CheckedContinuation<Data, Error>?

    /// Live-frame consumer (SceneSensor). Invoked from a Task hop off the video
    /// delegate — never blocks the capture queue.
    var frameConsumer: ((CVPixelBuffer, CMTime) -> Void)?
    /// UI → device point-of-interest converter. Production sets a
    /// `PreviewLayerDevicePointConverter` once the preview layer exists; tests
    /// inject a mock. Nil → identity fallback.
    var devicePointConverter: DevicePointConverter?

    @Published var auth: AuthState = .notDetermined
    @Published var isRunning = false
    @Published var errorMessage: String?
    @Published var capabilities = DeviceCapabilities.unknown
    @Published var captureMode: CaptureMode = .auto
    /// Photo vs video on the finder. Independent of `captureMode` (exposure program).
    @Published var mediaMode: MediaMode = .photo
    @Published var isRecording = false
    @Published var isFinishingRecording = false
    @Published var recordingStartedAt: Date?
    @Published var flash: FlashCycle = .off
    @Published var showGrid = true
    @Published var isFront = false
    /// Save front-camera stills mirrored, matching the (always mirrored) preview.
    @Published var mirrorFrontPhotos: Bool =
        UserDefaults.standard.object(forKey: CameraSession.mirrorFrontPhotosKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(mirrorFrontPhotos, forKey: Self.mirrorFrontPhotosKey) }
    }
    private static let mirrorFrontPhotosKey = "camera.mirrorFrontPhotos"
    @Published var exposureSeconds: Double = 1.0 / 60
    @Published var iso: Float = 100
    @Published var evBias: Float = 0
    @Published var exposureLocked = false
    @Published var focusLocked = false
    @Published var focusPoint: CGPoint?
    @Published var whiteBalanceLocked = false
    @Published var appliedRecipeId: String?
    @Published var appliedRecipeTitle: String?
    @Published var apertureGuidance: String?
    @Published var clampMessages: [String] = []
    @Published var applyNotes: [String] = []
    /// What the applied recipe could not do as written, and why. Shown on the finder, and
    /// nil again as soon as the recipe's exposure is replaced.
    @Published var recipeNotice: String?
    @Published var lensLabel = "1×"
    /// Live `videoZoomFactor` of the active camera. Pinch, recipe zoom, the
    /// 1×/2×/3× chips, lens switches and Reset camera all write through here.
    @Published var zoomFactor: Double = CameraDefaults.zoomFactor
    @Published var minZoomFactor: Double = 1
    @Published var maxZoomFactor: Double = 1
    @Published var lastThumb: UIImage?
    @Published var optimizeReason: String?
    /// Debounced subject-area changes (monitorSubjectAreaChange) — CameraView re-runs Auto Optimize.
    @Published var subjectAreaChangeToken: Int = 0
    /// Preview-only LUT id from previewLUT — never baked into JPEG.
    @Published var previewLUTId: String?
    /// Active Creative Look (user-applied). Baked into preview + still when intensity > 0.
    @Published var activeCreativeLook: CreativeLook? {
        didSet { clearLivePreviewIfIdle() }
    }
    /// Explicit hue / saturation / luminosity. Auto Optimize writes this; the
    /// user dials it afterwards. Identity leaves preview and still unchanged.
    @Published var colorGrade: ColorGrade = .identity {
        didSet { clearLivePreviewIfIdle() }
    }
    /// Finder frames with the look and grade applied. Empty when neither is set (raw preview).
    let livePreview = LivePreviewFeed()
    /// Who last wrote `colorGrade`. Nil when identity / never set.
    @Published private(set) var colorGradeOwner: LookOwner?
    /// Who set `activeCreativeLook` (nil when none). Selfie-aware Auto Optimize
    /// never replaces a `.user` / `.forced` look.
    @Published private(set) var activeLookOwner: LookOwner?
    @Published var pendingBracket: BracketTarget?
    @Published var simulatedApertureCoach: String?

    // Controls sheet state (Light / Lens / Capture)
    @Published var torchOn = false
    @Published var lowLightBoostOn = false
    @Published var videoHDROn = false
    @Published var preferredFrameRate: Double?
    @Published var selectedLens: LensChoice = .wide
    @Published var lensPosition: Double = 0.5

    enum LensChoice: String, CaseIterable, Identifiable {
        case ultraWide, wide, tele
        var id: String { rawValue }
        var label: String {
            switch self {
            case .ultraWide: return "UW"
            case .wide: return "Wide"
            case .tele: return "Tele"
            }
        }
    }

    var supportsTorch: Bool { input?.device.hasTorch == true }
    var supportsLowLightBoost: Bool { input?.device.isLowLightBoostSupported == true }
    var supportsVideoHDR: Bool { input?.device.activeFormat.isVideoHDRSupported == true }
    var supportsLensPosition: Bool {
        input?.device.isLockingFocusWithCustomLensPositionSupported == true
    }
    var pendingBracketStops: [Double]? { pendingBracket?.stops }

    /// Back-compat alias used by older notes paths.
    var creativeLook: CreativeLook? {
        get { activeCreativeLook }
        set {
            activeCreativeLook = newValue
            if newValue == nil { activeLookOwner = nil }
        }
    }

    var configured = false

    /// Bumped by `resetToDefaults`. Async work that writes to the device
    /// (custom exposure writes, the verify loop, the WB-lock-after-AE wait, a
    /// selfie look's capture light) snapshots it and drops its writes once a
    /// reset has happened — nothing in flight lands after "Reset camera".
    /// `apply(recipe:)` bumps it too, before its own work starts.
    private(set) var resetEpoch: UInt64 = 0
    /// Flash / grid values a recipe wrote over the user's own.
    private var flashOverride: RecipeOverride<FlashCycle>?
    private var gridOverride: RecipeOverride<Bool>?
    /// Exposure rules of the applied recipe, solved again when the light changes. Nil once
    /// the user, Auto Optimize or a reset sets the exposure.
    private var recipeExposure: RecipeExposureWatch?
    private var recipeExposureTask: Task<Void, Never>?
    /// The solve in progress after a light change.
    private var recipeExposureSolve: Task<Void, Never>?
    /// Photos, brackets and Auto Optimize runs in progress. The recipe's exposure waits for them.
    private var exposureUses = 0
    /// Selfie look → capture-light apply started by `setActiveLook`.
    private var selfieLightTask: Task<Void, Never>?
    /// Last live preview render, for the frame-rate cap.
    private var lastLivePreviewAt: CFTimeInterval = 0
    private var livePreviewInFlight = false
    /// Reset epoch the running verify loop belongs to (nil when idle).
    private var verifyResetEpoch: UInt64?
    private var interruptionObserver: NSObjectProtocol?
    private var interruptionEndedObserver: NSObjectProtocol?
    private var subjectAreaObserver: NSObjectProtocol?
    private var subjectAreaDebounceTask: Task<Void, Never>?
    private var monitorSubjectArea = false

    func checkAuth() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: auth = .authorized
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            Analytics.shared.track(granted ? "camera_permission_granted" : "camera_permission_denied", props: ["source": "camera_session"])
            auth = granted ? .authorized : .denied
        case .denied: auth = .denied
        case .restricted: auth = .restricted
        @unknown default: auth = .denied
        }
    }

    /// Re-reads camera permission **without** prompting (scene-phase resume:
    /// a foreground return must never pop the system dialog).
    func refreshAuthWithoutPrompt() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: auth = .authorized
        case .notDetermined: auth = .notDetermined
        case .denied: auth = .denied
        case .restricted: auth = .restricted
        @unknown default: auth = .denied
        }
    }

    /// Start/stop intent shared with the session queue. `start()` takes a
    /// token; `stop()` invalidates it, so an in-flight start (awaiting
    /// permission / configuration, or already queued) that lands after a
    /// stop — e.g. the app backgrounded or the tab switched mid-start —
    /// never leaves the session running.
    private let runIntent = CaptureRunIntent()

    /// Idempotent: a second call while running (or while another start is in
    /// flight) never double-starts — `startRunning()` only runs on the
    /// serial session queue, only for the latest intent, and only when the
    /// session isn't already running.
    func start() async {
        // Published flag (main actor): false after stop() / before first start.
        let wasRunning = isRunning
        let token = runIntent.begin()
        await checkAuth()
        guard auth == .authorized, runIntent.isCurrent(token) else { return }
        do {
            try await configureIfNeeded()
            guard runIntent.isCurrent(token) else { return }
            // Re-start safe: drop any prior observers before attaching new ones.
            unregisterInterruptionObservers()
            registerInterruptionObservers()
            let session = self.session
            let intent = runIntent
            let started: Bool = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                queue.async {
                    guard intent.isCurrent(token) else {
                        c.resume(returning: false)
                        return
                    }
                    if !session.isRunning { session.startRunning() }
                    // stop() raced in while startRunning() was blocking — undo
                    // here too (its own stopRunning block is queued behind us).
                    if !intent.isCurrent(token) {
                        if session.isRunning { session.stopRunning() }
                        c.resume(returning: false)
                        return
                    }
                    c.resume(returning: session.isRunning)
                }
            }
            guard runIntent.isCurrent(token) else { return }
            isRunning = started
            // (c) A (re)start — foreground return, tab switch — never restores a
            // locked / custom exposure: the device keeps its exposure mode across
            // stopRunning/startRunning, so a custom write from before the app
            // backgrounded would come back as a black, AE-locked finder.
            if started, !wasRunning { resetToContinuousAuto(reason: "session_start") }
            if started, mediaMode == .video {
                do {
                    try await applyMediaModeConfiguration(.video)
                } catch {
                    mediaMode = .photo
                    errorMessage = error.localizedDescription
                }
            }
            refreshReadouts()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Stops capture on the session queue. Safe to call repeatedly and while a
    /// `start()` is still in flight (that start is cancelled, see `runIntent`).
    func stop() {
        runIntent.cancel()
        unregisterInterruptionObservers()
        if movieOutput.isRecording {
            movieOutput.stopRecording()
        }
        let session = self.session
        queue.async {
            if session.isRunning { session.stopRunning() }
        }
        isRunning = false
        // stopRunning() drops the torch; keep the published state honest.
        torchOn = false
    }

    private func registerInterruptionObservers() {
        let center = NotificationCenter.default
        interruptionObserver = center.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            guard let self else { return }
            let reason = (notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int)
                .flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
            let message: String = {
                switch reason {
                case .audioDeviceInUseByAnotherClient, .videoDeviceInUseByAnotherClient:
                    return "Camera is being used by another app."
                case .videoDeviceNotAvailableDueToSystemPressure:
                    return "Camera paused due to system pressure."
                case .videoDeviceNotAvailableWithMultipleForegroundApps:
                    return "Camera unavailable while multitasking."
                case .videoDeviceNotAvailableInBackground:
                    // Expected on backgrounding — scene-phase handling stops/restarts.
                    return ""
                default:
                    return "Camera interrupted — tap to resume."
                }
            }()
            Task { @MainActor in self.errorMessage = message.isEmpty ? nil : message }
        }
        interruptionEndedObserver = center.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.errorMessage = nil }
        }
    }

    private func unregisterInterruptionObservers() {
        let center = NotificationCenter.default
        if let observer = interruptionObserver {
            center.removeObserver(observer)
            interruptionObserver = nil
        }
        if let observer = interruptionEndedObserver {
            center.removeObserver(observer)
            interruptionEndedObserver = nil
        }
        unregisterSubjectAreaObserver()
    }

    private func unregisterSubjectAreaObserver() {
        if let observer = subjectAreaObserver {
            NotificationCenter.default.removeObserver(observer)
            subjectAreaObserver = nil
        }
        subjectAreaDebounceTask?.cancel()
        subjectAreaDebounceTask = nil
    }

    /// Coalesces concurrent first starts (e.g. `.task` + scene `.active` at
    /// launch): both await the same configuration instead of adding the
    /// input/outputs twice.
    private var configureTask: Task<Void, Error>?

    private func configureIfNeeded() async throws {
        guard !configured else { return }
        if let pending = configureTask {
            try await pending.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { throw CamError.noDevice }
            try await self.performConfigure()
        }
        configureTask = task
        do {
            try await task.value
        } catch {
            configureTask = nil
            throw error
        }
    }

    private func performConfigure() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    session.beginConfiguration()
                    session.sessionPreset = .photo
                    guard let device = bestDevice(front: false) else { throw CamError.noDevice }
                    let inp = try AVCaptureDeviceInput(device: device)
                    guard session.canAddInput(inp) else { throw CamError.badInput }
                    session.addInput(inp)
                    guard session.canAddOutput(photoOutput) else { throw CamError.badOutput }
                    session.addOutput(photoOutput)
                    photoOutput.maxPhotoQualityPrioritization = .quality
                    // Silent viewfinder frames for the scene probe — no shutter, no flash.
                    // Delivered on `videoQueue`; latest frame retained for probe grabs.
                    videoOutput.alwaysDiscardsLateVideoFrames = true
                    videoOutput.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ]
                    videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
                    guard session.canAddOutput(videoOutput) else { throw CamError.badOutput }
                    session.addOutput(videoOutput)
                    session.commitConfiguration()
                    // Orientation/mirror must be set after the output joins the session
                    // (the connection only exists then). Runs on the main actor.
                    let output = videoOutput
                    Task { @MainActor in
                        self.applyVideoOutputOrientation(output: output, isFront: self.isFront)
                    }
                    Task { @MainActor in
                        self.input = inp
                        self.configured = true
                        self.updateCapabilities(device)
                        self.lensLabel = Self.label(for: device.deviceType)
                        self.publishZoomState(from: device)
                    }
                    cont.resume()
                } catch {
                    session.commitConfiguration()
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func bestDevice(front: Bool) -> AVCaptureDevice? {
        let pos: AVCaptureDevice.Position = front ? .front : .back
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera]
        let disc = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: pos)
        return disc.devices.first { $0.deviceType == .builtInWideAngleCamera } ?? disc.devices.first
    }

    /// Sets the video data output connection rotation so every frame handed to
    /// Vision is upright, and mirrors the front camera. Sensor-native frames are
    /// landscape; without this, Vision runs on sideways frames and every box it
    /// returns is in the wrong space.
    private func applyVideoOutputOrientation(output: AVCaptureVideoDataOutput, isFront: Bool) {
        guard let connection = output.connection(with: .video) else { return }
        if #available(iOS 17, *) {
            let angle = Self.videoRotationAngle(for: Self.currentInterfaceOrientation())
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        } else if connection.isVideoOrientationSupported {
            connection.videoOrientation = Self.videoOrientation(for: Self.currentInterfaceOrientation())
        }
        Self.setMirroring(isFront, on: output)
    }

    /// Explicit mirroring for an output's video connection. Session-queue safe.
    nonisolated private static func setMirroring(_ mirrored: Bool, on output: AVCaptureOutput) {
        guard let connection = output.connection(with: .video),
              connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }

    /// Re-apply rotation/mirror, e.g. on interface rotation or camera flip.
    /// Safe to call any time after `start()`.
    func updateVideoOutputOrientation() {
        applyVideoOutputOrientation(output: videoOutput, isFront: isFront)
        applyMovieOutputOrientation()
    }

    /// Clamp a custom shutter to one video frame while in video mode.
    func clampShutterForVideoIfNeeded(_ seconds: Double) -> Double {
        guard mediaMode == .video else { return seconds }
        let cap = activeVideoMaxFrameDurationSeconds()
        let clamped = VideoCapturePolicy.clampShutterForVideo(seconds, maxFrameDuration: cap)
        if clamped + 1e-9 < seconds {
            clampMessages.append(
                "Shutter \(RecipeCameraMapper.formatShutter(seconds)) clamped to one video frame (\(RecipeCameraMapper.formatShutter(clamped)))."
            )
        }
        return clamped
    }

    /// Clockwise rotation (degrees) that makes sensor-native landscape frames upright.
    static func videoRotationAngle(for orientation: UIInterfaceOrientation) -> CGFloat {
        switch orientation {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft: return 180
        case .landscapeRight: return 0
        @unknown default: return 90
        }
    }

    /// Rotation for the next still: the coordinator's horizon-level capture angle
    /// snapped to a quarter turn, or portrait (90) before a coordinator exists.
    /// The UI is portrait-only, so a phone held sideways must still produce a
    /// landscape photo — this is what does it.
    static func captureRotationAngle(horizonLevel: CGFloat?) -> CGFloat {
        guard let a = horizonLevel, a.isFinite else { return 90 }
        let snapped = (a / 90).rounded() * 90
        let wrapped = snapped.truncatingRemainder(dividingBy: 360)
        return wrapped < 0 ? wrapped + 360 : wrapped
    }

    /// Current still-capture rotation. Main actor (reads the coordinator).
    func currentCaptureRotationAngle() -> CGFloat {
        Self.captureRotationAngle(horizonLevel: rotationCoordinator?.videoRotationAngleForHorizonLevelCapture)
    }

    /// Sets the photo connection's rotation. Session-queue safe.
    nonisolated private static func setRotation(_ angle: CGFloat, on output: AVCaptureOutput) {
        guard let connection = output.connection(with: .video),
              connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    private static func videoOrientation(for orientation: UIInterfaceOrientation) -> AVCaptureVideoOrientation {
        switch orientation {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        @unknown default: return .portrait
        }
    }

    private static func currentInterfaceOrientation() -> UIInterfaceOrientation {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })?.interfaceOrientation
            ?? scenes.first?.interfaceOrientation
            ?? .portrait
    }

    func flipCamera() {
        guard VideoCapturePolicy.canFlipCamera(isRecording: isRecording, isFinishing: isFinishingRecording) else { return }
        let wantFront = !isFront
        queue.async { [weak self] in
            guard let self, let device = self.bestDevice(front: wantFront) else { return }
            do {
                let newIn = try AVCaptureDeviceInput(device: device)
                self.session.beginConfiguration()
                if let cur = self.input { self.session.removeInput(cur) }
                if self.session.canAddInput(newIn) { self.session.addInput(newIn) }
                self.session.commitConfiguration()
                Task { @MainActor in
                    self.input = newIn
                    self.isFront = wantFront
                    self.updateCapabilities(device)
                    self.lensLabel = Self.label(for: device.deviceType)
                    self.publishZoomState(from: device)
                    self.exposureLocked = false
                    self.focusLocked = false
                    self.releaseRecipeExposure()
                    // The input swap recreated the video connection: re-apply
                    // rotation + mirroring so Vision keeps getting upright frames.
                    self.updateVideoOutputOrientation()
                    // Per-device state belongs to the old camera.
                    self.selectedLens = .wide
                    self.focusPoint = nil
                    self.torchOn = false
                    self.lowLightBoostOn = false
                    self.videoHDROn = false
                }
            } catch {
                Task { @MainActor in self.errorMessage = error.localizedDescription }
            }
        }
    }

    private static func lens(for t: AVCaptureDevice.DeviceType) -> LensChoice {
        switch t {
        case .builtInUltraWideCamera: return .ultraWide
        case .builtInTelephotoCamera: return .tele
        default: return .wide
        }
    }

    private static func label(for t: AVCaptureDevice.DeviceType) -> String {
        switch t {
        case .builtInUltraWideCamera: return "0.5×"
        case .builtInTelephotoCamera: return "Tele"
        default: return "1×"
        }
    }

    func updateCapabilities(_ device: AVCaptureDevice) {
        let custom = device.isExposureModeSupported(.custom)
        capabilities = CameraValues.sanitized(DeviceCapabilities(
            supportsCustomExposure: custom,
            supportsExposureTargetBias: true,
            supportsWhiteBalanceLock: device.isWhiteBalanceModeSupported(.locked),
            supportsFocusLock: device.isFocusModeSupported(.locked),
            minExposureSeconds: CMTimeGetSeconds(device.activeFormat.minExposureDuration),
            maxExposureSeconds: CMTimeGetSeconds(device.activeFormat.maxExposureDuration),
            minISO: device.activeFormat.minISO,
            maxISO: device.activeFormat.maxISO,
            minEV: device.minExposureTargetBias,
            maxEV: device.maxExposureTargetBias,
            deviceTypeName: device.deviceType.rawValue
        ))
        if custom, mediaMode == .photo, device.position == .back, device.deviceType == .builtInWideAngleCamera {
            LongestShutter.record(capabilities.maxExposureSeconds)
        }
        publishZoomState(from: device)
    }

    /// Mirror the active device's zoom range and current factor into published
    /// state so the finder pinch and the zoom readout stay in sync after a
    /// configure, flip, lens switch, recipe apply, or reset.
    private func publishZoomState(from device: AVCaptureDevice) {
        minZoomFactor = Double(device.minAvailableVideoZoomFactor)
        maxZoomFactor = Double(device.maxAvailableVideoZoomFactor)
        zoomFactor = CameraZoomPolicy.clamp(
            Double(device.videoZoomFactor),
            min: minZoomFactor,
            max: maxZoomFactor
        )
    }

    // The dials: exposure set by hand ends the recipe's own exposure rules.

    @discardableResult
    func setShutter(_ seconds: Double) async -> CMTime {
        releaseRecipeExposure()
        return await writeShutter(seconds)
    }

    @discardableResult
    func setISO(_ value: Float) async -> CMTime {
        releaseRecipeExposure()
        return await writeISO(value)
    }

    func setEV(_ bias: Float) {
        releaseRecipeExposure()
        writeEV(bias)
    }

    /// Writes the shutter and returns the completion handler's syncTime
    /// (`.invalid` when the write couldn't be issued). Await the write before
    /// metering — see `issueExposureWrite`.
    @discardableResult
    func writeShutter(_ seconds: Double) async -> CMTime {
        guard let device = input?.device, device.isExposureModeSupported(.custom) else {
            clampMessages.append("Shutter lock unavailable on this lens/format.")
            return .invalid
        }
        guard CameraValues.finitePositive(seconds) != nil else { return .invalid }
        var clamped = ExposureClamp.clamp(
            durationSeconds: seconds, iso: device.iso, limits: liveExposureLimits(device)).durationSeconds
        if clamped != seconds {
            clampMessages.append("Shutter clamped to \(RecipeCameraMapper.formatShutter(clamped)).")
        }
        clamped = clampShutterForVideoIfNeeded(clamped)
        let epoch = resetEpoch
        let sync = await issueExposureWrite(
            duration: CMTime(seconds: clamped, preferredTimescale: 1_000_000),
            iso: ExposureClamp.clamp(durationSeconds: clamped, iso: device.iso,
                                     limits: liveExposureLimits(device)).iso)
        guard resetEpoch == epoch else { return .invalid } // "Reset camera" won
        exposureLocked = true
        exposureSeconds = CameraValues.exposure(clamped, fallback: exposureSeconds)
        if captureMode == .auto || captureMode == .program { captureMode = .shutter }
        return sync
    }

    /// Writes the ISO and returns the completion handler's syncTime
    /// (`.invalid` when the write couldn't be issued).
    @discardableResult
    func writeISO(_ value: Float) async -> CMTime {
        guard let device = input?.device, device.isExposureModeSupported(.custom) else {
            clampMessages.append("ISO lock unavailable on this lens/format.")
            return .invalid
        }
        guard CameraValues.finitePositive(value) != nil else { return .invalid }
        var live = ExposureClamp.clamp(
            durationSeconds: CMTimeGetSeconds(device.exposureDuration), iso: value,
            limits: liveExposureLimits(device))
        let videoDuration = clampShutterForVideoIfNeeded(live.durationSeconds)
        if videoDuration != live.durationSeconds {
            live = ExposureClamp.clamp(
                durationSeconds: videoDuration, iso: value, limits: liveExposureLimits(device))
        }
        let clamped = live.iso
        let epoch = resetEpoch
        let sync = await issueExposureWrite(
            duration: CMTime(seconds: live.durationSeconds, preferredTimescale: 1_000_000),
            iso: clamped)
        guard resetEpoch == epoch else { return .invalid } // "Reset camera" won
        exposureLocked = true
        iso = CameraValues.iso(clamped, fallback: iso)
        if captureMode == .auto { captureMode = .manual }
        return sync
    }

    /// Programs the exposure-target bias WITHOUT touching `exposureMode`.
    /// Previously this switched the device back to continuous auto-exposure,
    /// silently discarding custom shutter/ISO written just before it.
    private func writeEV(_ bias: Float) {
        guard let device = input?.device, bias.isFinite else { return }
        let clamped = min(max(bias, capabilities.minEV), capabilities.maxEV)
        configure(device) {
            device.setExposureTargetBias(clamped, completionHandler: nil)
        }
        evBias = CameraValues.evBias(clamped, fallback: evBias)
        exposureLocked = device.exposureMode == .custom
    }

    func unlockExposure() {
        releaseRecipeExposure()
        guard let device = input?.device else { return }
        configure(device) {
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
        }
        exposureLocked = false
    }

    /// Applies focus + exposure point of interest. Takes a **device** point
    /// (sensor space, 0…1) — callers must convert from UI space first via
    /// `focusOnUIPoint(_:lock:)` or `devicePointConverter`. Never stores the
    /// reticle: `focusPoint` is UI-space and is only written by `focusOnUIPoint`.
    ///
    /// `setsExposurePoint` (Part 0.1): Auto Optimize's apply path passes
    /// false — `convergeAutoExposure` already reset the exposure point to
    /// frame center and `verifyExposure` meters there; moving it to the
    /// face/subject after custom exposure was written would meter the face
    /// and could cancel (or double) the backlit EV correction. Tap-to-focus
    /// keeps the default true.
    func focus(at devicePoint: CGPoint, lock: Bool, setsExposurePoint: Bool = true) {
        guard let device = input?.device else { return }
        let clamped = CoordinateSpaces.clamp01(devicePoint)
        configure(device) {
            if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = clamped }
            if setsExposurePoint, device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = clamped }
            // `.autoFocus` scans once at the point of interest and then holds the
            // lens, so it serves both lock and non-lock. Writing `.locked` here
            // would freeze the lens where it is without ever focusing on the point.
            if device.isFocusModeSupported(.autoFocus) {
                device.focusMode = .autoFocus
            } else if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            } else if lock, device.isFocusModeSupported(.locked) {
                device.focusMode = .locked
            }
            // The exposure point only takes effect when the mode is (re)written.
            // Leave locked / custom exposure alone so applied dials survive a tap.
            if device.isExposurePointOfInterestSupported,
               device.exposureMode == .continuousAutoExposure {
                device.exposureMode = .continuousAutoExposure
            }
        }
        focusLocked = lock
    }

    /// UI-space entry point for tap-to-focus and Auto Optimize. Converts the
    /// UI-normalized point (top-left origin) to a device point of interest,
    /// applies it, and stores the **UI** point in `focusPoint` for the reticle.
    /// `setsExposurePoint` defaults to true (tap-to-focus behavior); Auto
    /// Optimize's apply path passes false (Part 0.1).
    func focusOnUIPoint(_ uiPoint: CGPoint, lock: Bool, setsExposurePoint: Bool = true) {
        let ui = CoordinateSpaces.clamp01(uiPoint)
        focusPoint = ui
        let device = devicePointConverter?.devicePoint(uiNormalized: ui) ?? ui
        focus(at: device, lock: lock, setsExposurePoint: setsExposurePoint)
    }

    /// Converts a UI-normalized point (top-left origin) to a device point of
    /// interest (sensor space). Used by Auto Optimize's Vision → device path.
    func devicePointOfInterest(fromUINormalized uiPoint: CGPoint) -> CGPoint {
        devicePointConverter?.devicePoint(uiNormalized: uiPoint) ?? CoordinateSpaces.clamp01(uiPoint)
    }

    func unlockFocus() {
        guard let device = input?.device else { return }
        configure(device) {
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
        }
        focusLocked = false
        focusPoint = nil
    }

    /// Writes phone-settable dials for Free Peek and Pro alike.
    /// Soft paywall is Optimize quota (`AutoOptimizeController.canRun`), not dial writes.
    /// Coach-only levers (aperture / ND / tripod) stay guidance via mapper notes — never forced as phone settings.
    /// Every recipe starts from the same baseline (`CameraResetPlan.recipeBaseline`).
    /// - Returns: false when a newer recipe or "Reset camera" took over: don't write
    ///   this recipe's extra targets on top.
    @discardableResult
    func apply(recipe: Recipe, dials: DialSettings? = nil) async -> Bool {
        let scene = ScenePresets.preset(recipeId: recipe.id)
        let selfie = SelfiePresets.preset(recipeId: recipe.id)
        let previousId = appliedRecipeId
        appliedRecipeId = recipe.id
        appliedRecipeTitle = recipe.title
        // Fence work still running for the previous recipe, then start this one's.
        resetEpoch &+= 1
        releaseRecipeExposure()
        selfieLightTask?.cancel()
        selfieLightTask = nil
        let epoch = resetEpoch
        await waitForSessionStart()
        guard resetEpoch == epoch else { return false }

        // Camera position first: each camera keeps its own exposure, WB and zoom.
        if selfie != nil {
            await ensureFrontCamera()
        } else if scene?.switchToRear == true {
            await ensureRearCamera()
        }
        guard resetEpoch == epoch else { return false }
        restoreRecipeBaseline(keepsLook: CameraResetPlan.recipeKeepsLook(
            activeLookId: activeCreativeLook?.id,
            owner: activeLookOwner,
            recipeLookId: scene?.lookId ?? selfie?.lookId,
            isScenePack: scene != nil,
            isSameRecipe: previousId == recipe.id))

        // iOS-only scene / video packs write PhoneTargets, looks, HSL, shutter
        // floors and media mode — skip the book-recipe dial mapper so EV and
        // shutter floors are not overwritten by parsed dial strings.
        if let scene {
            await applyScenePreset(scene)
            return resetEpoch == epoch
        }
        // A video recipe switched the finder to Video; core and selfie recipes are stills.
        if mediaMode == .video, ScenePresets.preset(recipeId: previousId ?? "")?.mediaMode == .video {
            await setMediaMode(.photo)
            guard resetEpoch == epoch else { return false }
        }

        let dials = dials ?? recipe.dials
        let mapped = RecipeCameraMapper.map(dials: dials, capabilities: capabilities)
        apertureGuidance = mapped.apertureGuidance
        applyNotes = mapped.notes + mapped.unsupported

        switch dials.mode {
        case .auto, .phoneHdr: captureMode = .auto
        case .aperturePriority: captureMode = .aperture
        case .shutterPriority: captureMode = .shutter
        case .manual: captureMode = .manual
        }

        if let s = mapped.shutterSeconds, capabilities.supportsCustomExposure {
            await applyRecipeExposure(.init(
                ev: Double(mapped.evCompensation ?? 0),
                shutterSeconds: s,
                isoCap: mapped.iso ?? (dials.iso?.lowercased() == "low" ? ScenePresets.lowISO : nil),
                isTripod: recipe.gear.contains(.tripod)))
        } else if let i = mapped.iso, capabilities.supportsCustomExposure {
            await setISO(i)
        }
        // EV is folded into the exposure solve when custom exposure was written;
        // programming a bias on top would fight the just-written shutter/ISO.
        if !ExposureApplyPolicy.wroteCustomExposure(shutter: mapped.shutterSeconds, iso: mapped.iso, supported: capabilities.supportsCustomExposure),
           let ev = mapped.evCompensation {
            setEV(ev)
        }
        // Selfie preset recipes carry front-camera targets + their look.
        if let selfie {
            await applySelfiePreset(selfie, switchToFront: true, setLook: true)
        }
        return resetEpoch == epoch
    }

    /// Library → Apply also switches tabs, and a camera (re)start puts exposure and
    /// focus back on auto. Wait (≤ 3 s) for it, so it cannot wipe the recipe.
    private func waitForSessionStart() async {
        guard configured else { return }
        for _ in 0..<60 where !isRunning {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Puts the active camera at the recipe baseline.
    private func restoreRecipeBaseline(keepsLook: Bool) {
        let before = resetState
        writeResetState(
            CameraResetPlan.recipeBaseline(
                before, keepsLook: keepsLook, flash: flashOverride, grid: gridOverride),
            before: before,
            reason: nil)
    }

    // MARK: - Selfie presets (front camera)

    /// Applies a selfie preset's capture targets on the front camera: EV via
    /// `ExposureApplyPolicy` (no custom shutter/ISO is written), Retina Flash via
    /// `flashMode` when supported, low-light boost when the device has it, face-weighted
    /// AF/AE, and (Studio Crisp) a white-balance hold once auto exposure settles.
    /// - switchToFront: Library apply flips to the front camera; a look-picker tap does not.
    /// - setLook: also activate the preset's look (Library apply). Intensity keeps the user's.
    func applySelfiePreset(_ preset: SelfiePresets.Preset, switchToFront: Bool, setLook: Bool) async {
        let epoch = resetEpoch
        if switchToFront, !isFront {
            await ensureFrontCamera()
        }
        guard resetEpoch == epoch else { return }
        if setLook {
            let current = activeCreativeLook?.id == preset.lookId ? activeCreativeLook?.intensity : nil
            let look = CreativeLook(id: preset.lookId, intensity: current ?? CreativeLookCatalog.defaultIntensity)
            activeCreativeLook = look
            activeLookOwner = .recipe
            applyNotes.append(
                String(format: "Look “\(look.displayName)” @ %.0f%% — baking still.", look.resolvedIntensity * 100)
            )
        }
        guard isFront else {
            applyNotes.append("Selfie light settings apply on the front camera.")
            return
        }
        var targets = preset.targets
        targets.creativeLook = nil // look handled above; never recurse through setActiveLook
        let userFlash = flash
        _ = await applyPhoneTargets(targets, autoApplyLook: true)
        guard resetEpoch == epoch else { return }
        if setLook, flash != userFlash {
            flashOverride = RecipeOverride(user: userFlash, recipe: flash)
        }
        if preset.meterOnFace {
            _ = await meterOnDetectedFace()
        }
        guard resetEpoch == epoch else { return }
        if preset.lockWhiteBalanceAfterAE {
            await lockWhiteBalanceAfterExposureSettles(minimumWait: 0.5)
        }
    }

    /// Flips to the front camera and waits (≤ 2 s) for the input swap to land.
    private func ensureFrontCamera() async {
        guard !isFront else { return }
        flipCamera()
        for _ in 0..<40 where !isFront {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Flips to the rear camera and waits (≤ 2 s) for the input swap to land.
    private func ensureRearCamera() async {
        guard isFront else { return }
        flipCamera()
        for _ in 0..<40 where isFront {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    // MARK: - Scene / video packs (iOS-only library presets)

    /// Applies an everyday / night / color-look / video pack preset: media mode,
    /// PhoneTargets (EV, WB, shutter, ISO, lens, fps), Creative Look, HSL,
    /// solved exposure (shutter floor, ISO cap), optional face metering, and WB hold.
    func applyScenePreset(_ preset: ScenePresets.Preset) async {
        let epoch = resetEpoch
        if mediaMode != preset.mediaMode {
            await setMediaMode(preset.mediaMode)
        }
        guard resetEpoch == epoch else { return }

        if let lookId = preset.lookId, CreativeLookCatalog.isKnown(lookId) {
            let current = activeCreativeLook?.id == lookId ? activeCreativeLook?.intensity : nil
            let look = CreativeLook(id: lookId, intensity: current ?? preset.lookIntensity)
            setActiveLook(look, owner: .recipe, applySelfieLight: false)
        }

        if let lens = preset.targets.cameraDevice, !isFront, switchCameraDevice(lens) {
            resetActiveDevice(reason: nil, clearsFrameRate: false)
        }
        var targets = preset.targets
        targets.creativeLook = nil
        targets.cameraDevice = nil // switched above
        let exposure = preset.exposureRequest
        if exposure != nil {
            // Solved below, once the lens and format are set.
            targets.shutter = nil
            targets.iso = nil
            targets.ev = nil
            targets.lowLightBoost = nil
        }
        _ = await applyPhoneTargets(targets, autoApplyLook: true)
        guard resetEpoch == epoch else { return }
        if preset.closeFocus { selectCloseFocusLens() }

        setColorGrade(preset.colorGrade, owner: .recipe)

        if preset.showGrid, !showGrid {
            gridOverride = RecipeOverride(user: false, recipe: true)
            showGrid = true
        }

        if let exposure {
            await applyRecipeExposure(exposure, lowLightBoost: preset.targets.lowLightBoost ?? false)
            guard resetEpoch == epoch else { return }
        }

        if preset.meterOnFace {
            _ = await meterOnDetectedFace()
        }
        guard resetEpoch == epoch else { return }

        if preset.lockWhiteBalanceAfterAE {
            await lockWhiteBalanceAfterExposureSettles(minimumWait: 0.5)
        }
        guard resetEpoch == epoch else { return }

        if preset.lockCurrentExposure {
            if capabilities.supportsCustomExposure {
                guard let settled = await meterSettledAutoExposure() else { return }
                _ = await setCustom(duration: settled.exposureSeconds, iso: settled.iso)
                applyNotes.append(
                    "Exposure locked at \(RecipeCameraMapper.formatShutter(settled.exposureSeconds)), ISO \(RecipeCameraMapper.formatISO(settled.iso))."
                )
            } else {
                applyNotes.append("This lens cannot lock exposure — keep the light steady and do not change settings between frames.")
            }
        }
        guard resetEpoch == epoch else { return }

        if let raw = preset.targets.shutter,
           let want = RecipeCameraMapper.parseShutter(raw),
           capabilities.maxExposureSeconds.isFinite,
           want > capabilities.maxExposureSeconds + 1e-6 {
            applyNotes.append(
                "Recipe shutter \(RecipeCameraMapper.formatShutter(want)) is longer than this format’s \(RecipeCameraMapper.formatShutter(capabilities.maxExposureSeconds)) limit."
            )
        }

        if let note = preset.applyNote {
            applyNotes.append(note)
        }
        apertureGuidance = nil
    }

    /// Sets the exposure the recipe's rules need, and keeps it right when the light changes.
    private func applyRecipeExposure(
        _ request: RecipeExposureSolver.Request, lowLightBoost: Bool = false
    ) async {
        guard capabilities.supportsCustomExposure else {
            if request.shutterSeconds != nil {
                clampMessages.append("Custom exposure unavailable on this lens/format — guidance only.")
            }
            writeEV(Float(request.ev))
            if lowLightBoost { setLowLightBoost(true) }
            return
        }
        let epoch = resetEpoch
        recipeExposure = RecipeExposureWatch(request: request, lowLightBoost: lowLightBoost)
        await solveRecipeExposure(isRepeat: false)
        guard resetEpoch == epoch, recipeExposure != nil else { return }
        recipeExposureTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.followLight()
            }
        }
    }

    /// The recipe's rules no longer decide the exposure, and what it said about it is over.
    func releaseRecipeExposure() {
        recipeNotice = nil
        recipeExposure = nil
        recipeExposureTask?.cancel()
        recipeExposureTask = nil
    }

    /// The camera format changed: solve for its limits.
    func invalidateRecipeExposure() { recipeExposure?.invalidate() }

    /// A photo, bracket or Auto Optimize run starts using the exposure. Balance with `endExposureUse`.
    func beginExposureUse() { exposureUses += 1 }
    func endExposureUse() { exposureUses -= 1 }

    private var isExposureInUse: Bool { exposureUses > 0 || isRecording || isFinishingRecording }

    /// A recording keeps its exposure to the end, so let a solve in progress finish first.
    func waitForRecipeExposure() async { await recipeExposureSolve?.value }

    private func followLight() async {
        guard isRunning, !isExposureInUse, let device = input?.device else {
            recipeExposure?.interrupt()
            return
        }
        let reading = RecipeExposureWatch.Reading(
            isCustom: device.exposureMode == .custom,
            shutterSeconds: CMTimeGetSeconds(device.exposureDuration),
            iso: device.iso,
            bias: device.exposureTargetBias,
            targetOffset: device.exposureTargetOffset)
        guard recipeExposure?.shouldSolve(reading, at: CACurrentMediaTime()) == true else { return }
        let solve = Task { await solveRecipeExposure(isRepeat: true) }
        recipeExposureSolve = solve
        await solve.value
        recipeExposureSolve = nil
    }

    /// Meters the scene in auto exposure, then writes the shutter and ISO the recipe's
    /// rules need at that brightness (`RecipeExposureSolver`). Stays in auto exposure
    /// when auto already follows them.
    private func solveRecipeExposure(isRepeat: Bool) async {
        guard let request = recipeExposure?.request, let boosts = recipeExposure?.lowLightBoost else { return }
        let epoch = resetEpoch
        // Boost brightens the picture by itself, so meter without it.
        if boosts, lowLightBoostOn { setLowLightBoost(false) }
        guard let settled = await meterSettledAutoExposure(recentersMeter: !isRepeat),
              resetEpoch == epoch, recipeExposure != nil, !(isRepeat && isExposureInUse) else { return }
        var limits = currentExposureLimits()
        if mediaMode == .video {
            limits.maxShutterSeconds = min(limits.maxShutterSeconds, activeVideoMaxFrameDurationSeconds())
        }
        let solution = RecipeExposureSolver.solve(
            request,
            metered: .init(
                shutterSeconds: settled.exposureSeconds, iso: settled.iso,
                targetOffset: settled.exposureTargetOffset),
            limits: limits)
        switch solution.exposure {
        case .auto(let ev):
            writeEV(Float(ev))
            // Boost only works in auto exposure.
            if boosts, !isRepeat || supportsLowLightBoost { setLowLightBoost(true) }
            if isRepeat, captureMode == .manual { captureMode = .auto }
        case .custom(let shutterSeconds, let iso):
            _ = await setCustom(duration: shutterSeconds, iso: iso)
            guard resetEpoch == epoch, recipeExposure != nil else { return }
            if captureMode == .auto { captureMode = .manual }
        }
        if let old = recipeExposure?.note { applyNotes.removeAll { $0 == old } }
        if let note = solution.note { applyNotes.append(note) }
        recipeExposure?.note = solution.note
        if recipeExposure?.shouldShow(solution.noticeKind) == true {
            if isRepeat { recipeNotice = solution.notice } else { addRecipeNotice(solution.notice) }
        }
        recipeExposure?.didSolve(solution, bias: evBias, at: CACurrentMediaTime())
    }

    private func addRecipeNotice(_ notice: String?) {
        guard let notice else { return }
        recipeNotice = [recipeNotice, notice].compactMap { $0 }.joined(separator: "\n")
    }

    /// Close-ups: switch to the rear lens that focuses closest and crop to fill the frame.
    private func selectCloseFocusLens() {
        guard !isFront, input != nil else { return }
        func lens(_ type: AVCaptureDevice.DeviceType) -> CloseFocusPolicy.Lens? {
            AVCaptureDevice.default(type, for: .video, position: .back).map {
                CloseFocusPolicy.Lens(
                    autofocus: $0.isFocusModeSupported(.continuousAutoFocus),
                    minimumFocusMM: $0.minimumFocusDistance > 0 ? $0.minimumFocusDistance : nil)
            }
        }
        let choice = CloseFocusPolicy.choose(
            ultraWide: lens(.builtInUltraWideCamera), wide: lens(.builtInWideAngleCamera))
        if choice.lens != selectedLens {
            selectLens(choice.lens)
            resetActiveDevice(reason: nil, clearsFrameRate: false)
        }
        setZoomFactor(choice.zoom)
        applyNotes.append(choice.note)
        addRecipeNotice(choice.notice)
    }

    /// Auto exposure's reading once a lens, format or mode change has reached the
    /// meter. Nil when a newer recipe or "Reset camera" took over during the wait.
    private func meterSettledAutoExposure(recentersMeter: Bool = true) async -> AEConvergeResult? {
        let epoch = resetEpoch
        // The first frames after a change still report the old exposure.
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard resetEpoch == epoch, let settled = try? await convergeAutoExposure(recentersMeter: recentersMeter),
              resetEpoch == epoch else { return nil }
        return settled
    }

    /// Face-weighted continuous AF/AE at the face the scene sensor last saw.
    /// Guards point-of-interest support (many front cameras are fixed-focus).
    @discardableResult
    func meterOnDetectedFace() async -> Bool {
        let epoch = resetEpoch
        let snapshot = await SceneSensor.shared.current()
        guard resetEpoch == epoch else { return false }
        guard snapshot.age < 3, snapshot.features.subjectKind == .face,
              let box = snapshot.features.subjectBox,
              let ui = SelfiePresets.faceMeteringPoint(uiFaceBox: box.cgRect),
              let device = input?.device else { return false }
        let dp = CoordinateSpaces.clamp01(devicePointOfInterest(fromUINormalized: ui))
        var wrote = false
        configure(device) {
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = dp
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                wrote = true
            }
            // Leave custom exposure alone; re-writing the mode applies the new point.
            if device.isExposurePointOfInterestSupported, device.exposureMode != .custom {
                device.exposurePointOfInterest = dp
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                wrote = true
            }
        }
        if wrote {
            focusPoint = ui
            focusLocked = false
        }
        return wrote
    }

    /// Hold white balance at the current gains once auto exposure stops adjusting (≤ 1.5 s).
    /// `minimumWait`: right after white balance went back to auto, the camera needs a
    /// moment to start adjusting; without the wait the previous recipe's gains would be held.
    func lockWhiteBalanceAfterExposureSettles(timeout: TimeInterval = 1.5, minimumWait: TimeInterval = 0) async {
        guard let device = input?.device else { return }
        guard device.isWhiteBalanceModeSupported(.locked) else {
            clampMessages.append("WB lock unavailable — guidance only.")
            return
        }
        let epoch = resetEpoch
        let start = Date()
        while Date().timeIntervalSince(start) < minimumWait
                || ((device.isAdjustingExposure || device.isAdjustingWhiteBalance)
                    && Date().timeIntervalSince(start) < timeout),
              resetEpoch == epoch {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        // "Reset camera" during the wait: keep continuous auto white balance.
        guard resetEpoch == epoch, !Task.isCancelled else { return }
        configure(device) { device.whiteBalanceMode = .locked }
        whiteBalanceLocked = true
        applyNotes.append("White balance held once exposure settled.")
    }


    /// Shared with Auto Optimize button + Camera voice. Wire keys locked to server #21.
    /// Always writes phone-settable levers (Free Peek + Pro). Capability-gate every lever;
    /// skip unsupported; never pretend aperture was set. Quota lives in AutoOptimizeController.
    @discardableResult
    func applyPhoneTargets(_ targets: PhoneTargets, autoApplyLook: Bool = false) async -> Bool {
        var wrote = false
        let epoch = resetEpoch

        // Prefer optical cameraDevice over zoom-only.
        // Front camera has one lens and no torch — skip both silently.
        if let cam = targets.cameraDevice, !isFront, switchCameraDevice(cam) {
            wrote = true
        }

        let durationSec = targets.exposureDurationSec
            ?? targets.shutter.flatMap { RecipeCameraMapper.parseShutter($0) }
        let isoVal: Float? = targets.iso.flatMap { RecipeCameraMapper.parseISO($0) }

        if durationSec != nil || isoVal != nil || targets.ev != nil { releaseRecipeExposure() }
        var wroteCustomExposure = false
        if let d = durationSec, let i = isoVal, capabilities.supportsCustomExposure {
            await setCustom(duration: d, iso: i)
            wrote = true
            wroteCustomExposure = true
        } else if let d = durationSec, capabilities.supportsCustomExposure {
            await writeShutter(d)
            wrote = true
            wroteCustomExposure = true
        } else if let i = isoVal, capabilities.supportsCustomExposure {
            await writeISO(i)
            wrote = true
            wroteCustomExposure = true
        } else if durationSec != nil || isoVal != nil {
            clampMessages.append("Custom exposure unavailable on this lens/format — guidance only.")
        }
        // "Reset camera" while the exposure write was in flight: the rest of
        // this apply belongs to a cancelled run.
        guard resetEpoch == epoch else { return false }

        // EV is folded into the ISO solve when custom shutter/ISO was written
        // this apply — programming a bias on top would fight the solve.
        // (setEV itself also never leaves .custom anymore; this skips the call entirely.)
        if let bias = ExposureApplyPolicy.evBiasToProgram(
            evRaw: targets.ev,
            wroteCustomExposure: wroteCustomExposure
        ) {
            writeEV(bias)
            wrote = true
        }

        if let lp = targets.lensPosition, setLensPosition(lp) {
            wrote = true
        }

        if let fp = targets.focusPoint {
            let lock = (targets.focusMode?.lowercased()).map { ["locked", "lock", "near"].contains($0) } ?? true
            // focusPoint is UI-space (top-left normalized); convert to device space.
            // Part 0.1: focus moves, the exposure point stays where
            // convergeAutoExposure put it (frame center).
            focusOnUIPoint(fp.cgPoint, lock: lock,
                           setsExposurePoint: FocusPointPolicy.setsExposurePoint(for: .autoOptimizeApply))
            wrote = true
        } else if targets.lensPosition == nil, let focusMode = targets.focusMode?.lowercased() {
            switch focusMode {
            case "locked", "lock", "near":
                focusOnUIPoint(focusPoint ?? CGPoint(x: 0.5, y: 0.5), lock: true,
                               setsExposurePoint: FocusPointPolicy.setsExposurePoint(for: .autoOptimizeApply))
                wrote = true
            case "continuous", "auto", "infinity":
                unlockFocus()
                wrote = true
            default:
                clampMessages.append("Focus mode “\(focusMode)” left as guidance.")
            }
        }

        if let factor = targets.zoom {
            setZoomFactor(factor)
            wrote = true
        }

        if let wb = targets.whiteBalance, applyWhiteBalance(wb) {
            wrote = true
        }

        if let torch = targets.torch, !isFront, applyTorch(torch) {
            wrote = true
        }
        if let flashMode = targets.flash, applyFlash(flashMode) {
            wrote = true
        }

        if let boost = targets.lowLightBoost, setLowLightBoost(boost) {
            wrote = true
        }
        if let hdr = targets.videoHDR, setVideoHDR(hdr) {
            wrote = true
        }

        if targets.frameRate != nil || targets.preferFormatHint != nil {
            if setFrameRate(targets.frameRate, preferFormatHint: targets.preferFormatHint) {
                wrote = true
            }
        }

        if let monitor = targets.monitorSubjectAreaChange {
            setSubjectAreaMonitoring(monitor)
            wrote = true
        }

        if let dims = targets.maxPhotoDimensions, applyMaxPhotoDimensions(dims) {
            wrote = true
        }

        if let stops = targets.bracket?.stops, !stops.isEmpty {
            pendingBracket = targets.bracket
            applyNotes.append(
                "Bracket \(stops.map { String(format: "%+.1f", $0) }.joined(separator: ", ")) EV — use bracket capture to save burst."
            )
            wrote = true
        } else {
            pendingBracket = nil
        }

        // P1 — previewLUT is preview-only (never bake into JPEG).
        if let lut = targets.previewLUT, !lut.isEmpty {
            previewLUTId = lut
            applyNotes.append("Preview LUT “\(lut)” — preview only, not baked into capture.")
            wrote = true
        } else {
            previewLUTId = nil
        }

        // creativeLook: AO keeps suggest-via-chip; Recommend auto-applies so the viewfinder changes immediately.
        if let look = targets.creativeLook, !look.id.isEmpty {
            if autoApplyLook {
                setActiveLook(look)
                wrote = true
            } else {
                let intensity = look.intensity ?? CreativeLookCatalog.defaultIntensity
                applyNotes.append(
                    String(format: "Suggested look “\(look.id)” @ %.0f%% — Apply from chip to bake preview & still.", intensity * 100)
                )
                wrote = true
            }
        }

        // P1 — simulatedAperture only if OS API exists; else coach.
        // Dead-end "guidance only" / "not available" copy is not pushed to clampMessages when auto-applying
        // (Recommend) — those banners feel like a failed apply. Coach string still set for dials sheet.
        if let sa = targets.simulatedAperture {
            if applySimulatedAperture(sa) {
                wrote = true
            } else {
                let msg = String(format: "f/%.1f guidance only — phone lens is fixed.", sa)
                simulatedApertureCoach = msg
                if !autoApplyLook {
                    clampMessages.append(msg)
                }
            }
        }

        return wrote
    }

    /// Apply a zoom factor on the active camera. Recipe / dial writes announce
    /// a clamp; live pinch updates pass `announceClamp: false` so holding past
    /// min/max does not flood `clampMessages`.
    func setZoomFactor(_ factor: Double, announceClamp: Bool = true) {
        guard let device = input?.device else { return }
        let minZ = Double(device.minAvailableVideoZoomFactor)
        let maxZ = Double(device.maxAvailableVideoZoomFactor)
        minZoomFactor = minZ
        maxZoomFactor = maxZ
        let clamped = CameraZoomPolicy.clamp(factor, min: minZ, max: maxZ)
        if announceClamp, abs(clamped - factor) > 0.01 {
            clampMessages.append(String(format: "Zoom %.2f× clamped to %.2f×", factor, clamped))
        }
        configure(device) {
            if device.isRampingVideoZoom {
                device.cancelVideoZoomRamp()
            }
            device.videoZoomFactor = CGFloat(clamped)
        }
        zoomFactor = clamped
        lensLabel = CameraZoomPolicy.label(clamped)
    }

    /// Live finder pinch. Scales from the zoom at gesture start and clamps to
    /// the current camera — no clamp banner, no lens switch.
    func applyPinchZoom(start: Double, magnification: Double) {
        let minZ: Double
        let maxZ: Double
        if let device = input?.device {
            minZ = Double(device.minAvailableVideoZoomFactor)
            maxZ = Double(device.maxAvailableVideoZoomFactor)
        } else {
            minZ = minZoomFactor
            maxZ = maxZoomFactor
        }
        let next = CameraZoomPolicy.factor(
            start: start,
            magnification: magnification,
            min: minZ,
            max: maxZ
        )
        setZoomFactor(next, announceClamp: false)
    }

    func clearRecipe() {
        appliedRecipeId = nil
        appliedRecipeTitle = nil
        apertureGuidance = nil
        clampMessages = []
        applyNotes = []
        optimizeReason = nil
        previewLUTId = nil
        activeCreativeLook = nil
        activeLookOwner = nil
        clearColorGrade()
        pendingBracket = nil
        preferredFrameRate = nil
        simulatedApertureCoach = nil
        setSubjectAreaMonitoring(false)
        captureMode = .auto
        unlockExposure()
        unlockFocus()
    }

    /// Writes shutter + ISO together and returns the completion handler's
    /// syncTime (`.invalid` when the write couldn't be issued).
    @discardableResult
    private func setCustom(duration: Double, iso isoVal: Float) async -> CMTime {
        guard let device = input?.device, device.isExposureModeSupported(.custom),
              CameraValues.finitePositive(duration) != nil, CameraValues.finitePositive(isoVal) != nil else { return .invalid }
        // (a) Clamp to the CURRENT device's active format — not the published
        // capabilities, which lag a flip / format change.
        let c = ExposureClamp.clamp(durationSeconds: duration, iso: isoVal, limits: liveExposureLimits(device))
        let d = clampShutterForVideoIfNeeded(c.durationSeconds)
        let i = ExposureClamp.clamp(durationSeconds: d, iso: c.iso, limits: liveExposureLimits(device)).iso
        let epoch = resetEpoch
        let sync = await issueExposureWrite(
            duration: CMTime(seconds: d, preferredTimescale: 1_000_000),
            iso: i)
        guard resetEpoch == epoch else { return .invalid } // "Reset camera" won
        exposureLocked = true
        exposureSeconds = CameraValues.exposure(d, fallback: exposureSeconds)
        iso = CameraValues.iso(i, fallback: iso)
        return sync
    }

    // MARK: - Awaitable exposure writes (A1)

    /// Epoch of the most recently *issued* custom-exposure write, plus the
    /// task that resolves with its completion-handler syncTime. Assigned
    /// synchronously when the write is issued — `verifyExposure` awaits this
    /// instead of a timestamp left over from an earlier write.
    private var exposureWriteEpoch: UInt64 = 0
    private var inFlightExposureWrite: (epoch: UInt64, task: Task<CMTime, Never>)?

    /// Issues one custom-exposure write and returns the completion handler's
    /// syncTime. The write is tracked by epoch so a later `verifyExposure`
    /// awaits exactly the write its iteration issued.
    ///
    /// The write itself is issued by a task created synchronously with the
    /// epoch bump (no suspension between the two, so ordering is exact);
    /// the task resolves with the `setExposureModeCustom` completion
    /// handler's syncTime.
    private func issueExposureWrite(duration: CMTime, iso: Float) async -> CMTime {
        exposureWriteEpoch &+= 1
        let epoch = exposureWriteEpoch
        let issuedResetEpoch = resetEpoch
        let task = Task<CMTime, Never> { @MainActor [weak self] in
            await withCheckedContinuation { (c: CheckedContinuation<CMTime, Never>) in
                // A reset landed between issue and write: drop the write so
                // custom exposure never comes back after "Reset camera".
                guard let self, let device = self.input?.device,
                      self.resetEpoch == issuedResetEpoch else {
                    c.resume(returning: .invalid)
                    return
                }
                self.configure(device) {
                    device.setExposureModeCustom(duration: duration, iso: iso) { syncTime in
                        c.resume(returning: syncTime)
                    }
                }
            }
        }
        inFlightExposureWrite = (epoch: epoch, task: task)
        let syncTime = await task.value
        if inFlightExposureWrite?.epoch == epoch { inFlightExposureWrite = nil }
        return syncTime
    }

    /// Awaits the most recently issued exposure write when it is still in
    /// flight (covers fire-and-forget issuers such as dial taps). Normally a
    /// no-op: awaited issuers have already completed.
    private func awaitInFlightExposureWrite() async {
        if let inFlight = inFlightExposureWrite {
            _ = await inFlight.task.value
        }
    }


    // MARK: - phoneTargets helpers (#21 wire keys, capability-gated)

    @discardableResult
    func setLensPosition(_ position: Double) -> Bool {
        guard let device = input?.device else { return false }
        guard device.isLockingFocusWithCustomLensPositionSupported else {
            clampMessages.append("Lens position lock unsupported — focus guidance only.")
            return false
        }
        let clamped = Float(min(max(position, 0), 1))
        configure(device) {
            device.setFocusModeLocked(lensPosition: clamped, completionHandler: nil)
        }
        focusLocked = true
        lensPosition = Double(clamped)
        return true
    }

    @discardableResult
    func applyWhiteBalance(_ target: WhiteBalanceTarget) -> Bool {
        guard let device = input?.device else { return false }
        guard device.isWhiteBalanceModeSupported(.locked) else {
            clampMessages.append("WB lock unavailable — guidance only.")
            return false
        }
        switch target {
        case .mode(let raw):
            let key = raw.lowercased()
            if key == "auto" || key == "continuous" {
                configure(device) {
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                }
                whiteBalanceLocked = false
                return true
            }
            let kelvin: Float? = {
                switch key {
                case "daylight", "sunny": return 5600
                case "cloudy": return 6000
                case "shade": return 7000
                case "tungsten", "incandescent": return 3200
                case "fluorescent": return 4000
                case "flash": return 5500
                default:
                    let digits = key.filter { $0.isNumber || $0 == "." }
                    return digits.isEmpty ? nil : Float(digits)
                }
            }()
            if let k = kelvin, k > 0 {
                return lockWhiteBalance(device: device, temperature: k, tint: 0)
            }
            configure(device) { device.whiteBalanceMode = .locked }
            whiteBalanceLocked = true
            applyNotes.append("WB “\(raw)” locked (mode only).")
            return true
        case .temperatureTint(let temperature, let tint):
            return lockWhiteBalance(
                device: device,
                temperature: Float(temperature ?? 5600),
                tint: Float(tint ?? 0)
            )
        case .gains(let redGain, let greenGain, let blueGain):
            var gains = device.deviceWhiteBalanceGains
            if let r = redGain { gains.redGain = clampGain(Float(r), device: device) }
            if let g = greenGain { gains.greenGain = clampGain(Float(g), device: device) }
            if let b = blueGain { gains.blueGain = clampGain(Float(b), device: device) }
            let locked = clampedGains(gains, device: device)
            configure(device) {
                device.setWhiteBalanceModeLocked(with: locked, completionHandler: nil)
            }
            whiteBalanceLocked = true
            return true
        }
    }

    private func lockWhiteBalance(device: AVCaptureDevice, temperature: Float, tint: Float) -> Bool {
        let tempTint = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: temperature, tint: tint)
        let gains = clampedGains(device.deviceWhiteBalanceGains(for: tempTint), device: device)
        configure(device) {
            device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        }
        whiteBalanceLocked = true
        return true
    }

    private func clampGain(_ v: Float, device: AVCaptureDevice) -> Float {
        min(max(v, 1.0), device.maxWhiteBalanceGain)
    }

    private func clampedGains(_ gains: AVCaptureDevice.WhiteBalanceGains, device: AVCaptureDevice) -> AVCaptureDevice.WhiteBalanceGains {
        var g = gains
        g.redGain = clampGain(g.redGain, device: device)
        g.greenGain = clampGain(g.greenGain, device: device)
        g.blueGain = clampGain(g.blueGain, device: device)
        return g
    }

    @discardableResult
    func applyTorch(_ torch: TorchTarget) -> Bool {
        guard let device = input?.device, device.hasTorch else {
            clampMessages.append("Torch unavailable on this camera.")
            return false
        }
        let mode = torch.mode.lowercased()
        configure(device) {
            do {
                switch mode {
                case "on":
                    let level = Float(min(max(torch.level ?? 1.0, 0.01), 1.0))
                    if device.isTorchModeSupported(.on) {
                        try device.setTorchModeOn(level: level)
                    }
                case "auto":
                    if device.isTorchModeSupported(.auto) {
                        device.torchMode = .auto
                    } else if device.isTorchModeSupported(.off) {
                        device.torchMode = .off
                    }
                default:
                    if device.isTorchModeSupported(.off) { device.torchMode = .off }
                }
            } catch {
                Task { @MainActor in self.clampMessages.append("Torch: \(error.localizedDescription)") }
            }
        }
        torchOn = (torch.mode.lowercased() == "on")
        return true
    }

    func setTorch(_ on: Bool) {
        _ = applyTorch(TorchTarget(mode: on ? "on" : "off", level: on ? 1.0 : nil))
    }

    /// Brief torch blink on the back camera when the user selects Flash On, so the
    /// mode change is visible in the preview (still flash only fires on the next still).
    /// Leaves `flash` as `.on` for AVCapturePhotoSettings; torch returns to off.
    func pulseTorchForFlashPreview() {
        guard !isFront, supportsTorch else { return }
        guard let device = input?.device, device.hasTorch, device.isTorchModeSupported(.on) else { return }
        configure(device) {
            do { try device.setTorchModeOn(level: 0.35) } catch { /* ignore */ }
        }
        torchOn = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard let device = self.input?.device, device.hasTorch else { return }
            self.configure(device) {
                if device.isTorchModeSupported(.off) { device.torchMode = .off }
            }
            self.torchOn = false
        }
    }

    @discardableResult
    func applyFlash(_ raw: String) -> Bool {
        let wanted: FlashCycle
        switch raw.lowercased() {
        case "on": wanted = .on
        case "auto": wanted = .auto
        default: wanted = .off
        }
        // Front camera: no torch; Retina Flash (screen flash) rides AVCapturePhotoSettings.flashMode
        // only when the photo output lists it. Otherwise say so and keep going.
        if isFront, wanted != .off, !photoOutput.supportedFlashModes.contains(wanted.av) {
            clampMessages.append("Front flash isn’t available on this camera — shooting with available light.")
            flash = .off
            return false
        }
        flash = wanted
        return true
    }

    @discardableResult
    func setLowLightBoost(_ enabled: Bool) -> Bool {
        guard let device = input?.device else { return false }
        guard device.isLowLightBoostSupported else {
            clampMessages.append("Low-light boost unsupported on this device.")
            return false
        }
        configure(device) {
            device.automaticallyEnablesLowLightBoostWhenAvailable = enabled
        }
        lowLightBoostOn = enabled
        return true
    }

    @discardableResult
    func setVideoHDR(_ enabled: Bool) -> Bool {
        guard let device = input?.device else { return false }
        guard device.activeFormat.isVideoHDRSupported else {
            clampMessages.append("Video HDR unsupported on active format — still capture unaffected.")
            return false
        }
        configure(device) {
            if enabled {
                device.automaticallyAdjustsVideoHDREnabled = true
            } else {
                device.automaticallyAdjustsVideoHDREnabled = false
                device.isVideoHDREnabled = false
            }
        }
        videoHDROn = enabled
        return true
    }

    @discardableResult
    func switchCameraDevice(_ name: String) -> Bool {
        let key = name.lowercased()
            .replacingOccurrences(of: "builtin", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
        let wantType: AVCaptureDevice.DeviceType? = {
            switch key {
            case "ultrawide", "ultrawidecamera", "0.5": return .builtInUltraWideCamera
            case "tele", "telephoto", "telephotocamera", "2", "3": return .builtInTelephotoCamera
            case "wide", "wideangle", "wideanglecamera", "1": return .builtInWideAngleCamera
            default: return nil
            }
        }()
        guard let wantType else {
            clampMessages.append("Unknown cameraDevice “\(name)” — left unchanged.")
            return false
        }
        let pos: AVCaptureDevice.Position = isFront ? .front : .back
        let disc = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
            mediaType: .video,
            position: pos
        )
        guard let device = disc.devices.first(where: { $0.deviceType == wantType }) else {
            clampMessages.append("cameraDevice \(name) not available — try zoom instead.")
            return false
        }
        defer {
            // The lens buttons follow recipes and Auto Optimize too, not only taps.
            if let active = input?.device.deviceType { selectedLens = Self.lens(for: active) }
        }
        if input?.device.uniqueID == device.uniqueID {
            lensLabel = Self.label(for: device.deviceType)
            publishZoomState(from: device)
            return true
        }
        do {
            let newIn = try AVCaptureDeviceInput(device: device)
            session.beginConfiguration()
            if let cur = input { session.removeInput(cur) }
            if session.canAddInput(newIn) {
                session.addInput(newIn)
            } else {
                session.commitConfiguration()
                clampMessages.append("Could not switch to \(name).")
                return false
            }
            session.commitConfiguration()
            input = newIn
            updateCapabilities(device)
            lensLabel = Self.label(for: device.deviceType)
            publishZoomState(from: device)
            exposureLocked = false
            focusLocked = false
            recipeExposure?.invalidate()
            updateVideoOutputOrientation()
            return true
        } catch {
            clampMessages.append("cameraDevice switch failed: \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    func setFrameRate(_ fps: Double?, preferFormatHint: String?) -> Bool {
        guard let device = input?.device else { return false }
        var choseFormat = false
        if let hint = preferFormatHint?.lowercased(), !hint.isEmpty {
            if let fmt = pickFormat(device: device, hint: hint) {
                configure(device) { device.activeFormat = fmt }
                updateCapabilities(device)
                choseFormat = true
            } else {
                clampMessages.append("Format hint “\(preferFormatHint!)” unavailable — skipped.")
            }
        }
        guard let fps, let fpsInt = CameraValues.safeRoundedInt(fps), fps > 0, fpsInt <= 1000 else { return choseFormat }
        let duration = CMTime(value: 1, timescale: CMTimeScale(max(1, fpsInt)))
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        guard !ranges.isEmpty else {
            clampMessages.append("No frame-rate ranges for active format — skipped.")
            return choseFormat
        }
        // minFrameDuration = fastest allowed; maxFrameDuration = slowest allowed
        let minD = ranges.map(\.minFrameDuration).min(by: { CMTimeCompare($0, $1) < 0 })!
        let maxD = ranges.map(\.maxFrameDuration).max(by: { CMTimeCompare($0, $1) < 0 })!
        var use = duration
        if CMTimeCompare(duration, minD) < 0 { use = minD }
        if CMTimeCompare(duration, maxD) > 0 { use = maxD }
        if CMTimeCompare(use, duration) != 0 {
            clampMessages.append(String(format: "frameRate %.0f fps clamped to device range.", fps))
        }
        configure(device) {
            device.activeVideoMinFrameDuration = use
            device.activeVideoMaxFrameDuration = use
        }
        preferredFrameRate = fps
        return true
    }

    func setPreferredFrameRate(_ fps: Double) {
        _ = setFrameRate(fps, preferFormatHint: nil)
    }

    private func pickFormat(device: AVCaptureDevice, hint: String) -> AVCaptureDevice.Format? {
        let want4k = hint.contains("4k") || hint.contains("2160")
        let want1080 = hint.contains("1080")
        let want60 = hint.contains("60")
        let want30 = hint.contains("30")
        let targetFps: Double = want60 ? 60 : (want30 ? 30 : 0)
        return device.formats.reversed().first { fmt in
            let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
            let h = Int(dims.height)
            if want4k && h < 2160 { return false }
            if want1080 && !(h == 1080 || h == 1920) { return false }
            if targetFps > 0 {
                let maxFps = fmt.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
                if maxFps + 0.1 < targetFps { return false }
            }
            return true
        }
    }

    func setSubjectAreaMonitoring(_ enabled: Bool) {
        monitorSubjectArea = enabled
        guard let device = input?.device else { return }
        configure(device) {
            device.isSubjectAreaChangeMonitoringEnabled = enabled
        }
        unregisterSubjectAreaObserver()
        guard enabled else { return }
        subjectAreaObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.subjectAreaDidChangeNotification,
            object: device,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.subjectAreaDebounceTask?.cancel()
                self.subjectAreaDebounceTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    guard !Task.isCancelled else { return }
                    self.subjectAreaChangeToken &+= 1
                }
            }
        }
    }

    @discardableResult
    func applyMaxPhotoDimensions(_ dims: MaxPhotoDimensions) -> Bool {
        let w = Int(dims.width.rounded())
        let h = Int(dims.height.rounded())
        guard w > 0, h > 0 else { return false }
        if #available(iOS 16.0, *) {
            let want = CMVideoDimensions(width: Int32(w), height: Int32(h))
            let supported = photoOutput.maxPhotoDimensions
            photoOutput.maxPhotoDimensions = want
            applyNotes.append(
                "maxPhotoDimensions \(w)×\(h) requested (device may clamp; active \(supported.width)×\(supported.height))."
            )
            return true
        }
        clampMessages.append("maxPhotoDimensions requires iOS 16+ — skipped.")
        return false
    }

    @discardableResult
    func applySimulatedAperture(_ value: Double) -> Bool {
        // Fixed phone lenses: no public AVFoundation aperture write on current deployment.
        // Gate future OS APIs here; until then → coach only (never pretend hardware f-stop).
        _ = value
        return false
    }

    /// Bracketed stills when `bracket.stops` present. Sequential EV-bias best-effort
    /// (AVCapturePhotoBracketSettings when hardware allows — limits documented in README).
    func captureBracketBurst(stops: [Double]? = nil, saveToLibrary: Bool = true) async throws -> [Data] {
        guard mediaMode == .photo else { throw CamError.videoModeStillCapture }
        let evStops = stops ?? pendingBracket?.stops ?? []
        guard !evStops.isEmpty else { throw CamError.captureFailed }
        let limited = Array(evStops.prefix(9))
        // Finish the burst's bakes and saves even if the user leaves the app mid-burst.
        let backgroundTask = BackgroundTaskAssertion(name: "bracket-burst")
        defer { backgroundTask.end() }
        beginExposureUse()
        defer { endExposureUse() }
        var results: [Data] = []
        let previousEV = evBias
        defer { writeEV(previousEV) }
        for stop in limited {
            writeEV(Float(stop))
            try? await Task.sleep(nanoseconds: 120_000_000)
            let data = try await capturePhoto()
            results.append(data)
            if saveToLibrary {
                try? await PhotoLibrarySaver.saveJPEG(data)
            }
        }
        applyNotes.append(
            "Bracket burst: \(results.count)/\(limited.count) frames saved (sequential EV bias best-effort)."
        )
        return results
    }

    /// Strong refs to in-flight bracket delegates (AVFoundation does not
    /// retain the delegate passed to `capturePhoto`).
    private var activeBracketDelegates: [AOBracketPhotoDelegate] = []

    /// True while the device holds system auto exposure, so the EV-bias dial
    /// actually moves exposure. In `.custom` the EV dial is a no-op (the
    /// controller never calls setEV after custom writes). No device (unit
    /// tests) → nothing custom was ever written → true.
    var isAutoExposure: Bool {
        guard let device = input?.device else { return true }
        return device.exposureMode != .custom
    }

    /// Phase 3 opt-in bracket: frames at the given EV offsets via
    /// AVCapturePhotoBracketSettings + AVCaptureManualExposureBracketedStillImageSettings.
    /// Uses its own delegate — never touches the normal capture path's
    /// `photoCont`. Throws when the session isn't running or the bracket fails.
    ///
    /// `motionCapShutter`: positive offsets past this motion-safe cap hold
    /// the shutter at the cap and raise ISO instead (Section D).
    ///
    /// Assumed-but-unverified on device: bracketed frames each deliver one
    /// `didFinishProcessingPhoto` before `didFinishCaptureFor`; the
    /// per-frame EV offset is read back from EXIF (order-independent).
    func captureExposureBracket(evOffsets: [Float], motionCapShutter: Double? = nil) async throws -> AOBracketFrames {
        beginExposureUse()
        defer { endExposureUse() }
        let baseShutter = exposureSeconds
        let baseISO = iso
        let caps = capabilities
        let maxQuality = photoOutput.maxPhotoQualityPrioritization
        let mirror = isFront && mirrorFrontPhotos
        let rotation = currentCaptureRotationAngle()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<AOBracketFrames, Error>) in
            queue.async { [weak self] in
                guard let self else { cont.resume(throwing: CamError.noDevice); return }
                guard self.session.isRunning else {
                    cont.resume(throwing: CamError.captureFailed); return
                }
                guard !self.photoOutput.connections.isEmpty else {
                    cont.resume(throwing: CamError.badOutput); return
                }
                let manual = AOBracketCapture.bracketedSettings(
                    baseShutter: baseShutter,
                    baseISO: baseISO,
                    offsets: evOffsets,
                    minShutter: caps.minExposureSeconds,
                    maxShutter: caps.maxExposureSeconds,
                    motionCapShutter: motionCapShutter,
                    maxISO: caps.maxISO)
                guard !manual.isEmpty else { cont.resume(throwing: CamError.captureFailed); return }
                // Processed (non-RAW) bracket: rawPixelFormatType 0 + explicit
                // JPEG processed format + the 5 manual-exposure bracket settings.
                let settings = AVCapturePhotoBracketSettings(
                    rawPixelFormatType: 0,
                    processedFormat: [AVVideoCodecKey: AVVideoCodecType.jpeg],
                    bracketedSettings: manual)
                // Must match photoOutput.maxPhotoQualityPrioritization or AVFoundation aborts (SIGABRT).
                settings.photoQualityPrioritization = maxQuality
                let delegate = AOBracketPhotoDelegate(continuation: cont)
                delegate.onDone = { [weak self, weak delegate] in
                    Task { @MainActor in
                        self?.activeBracketDelegates.removeAll { $0 === delegate }
                    }
                }
                self.activeBracketDelegates.append(delegate)
                Self.setRotation(rotation, on: self.photoOutput)
                Self.setMirroring(mirror, on: self.photoOutput)
                self.photoOutput.capturePhoto(with: settings, delegate: delegate)
            }
        }
    }


    // MARK: - Creative Look (user apply) + lens pick


    /// Drop non-actionable "not available" / "guidance only" / unsupported banners after Recommend.
    /// Keeps dial clamps the user can act on (zoom clamped, EV limited, etc.).
    func suppressDeadEndClampMessages() {
        let dead = ["not available", "unavailable", "unsupported", "guidance only", "couldn’t apply", "couldn't apply", "left as guidance", "left unchanged"]
        clampMessages.removeAll { msg in
            let lower = msg.lowercased()
            return dead.contains { lower.contains($0) }
        }
    }

    /// - owner: who picked the look (`SelfieAutoPolicy` never replaces a `.user` / `.forced` look).
    /// - applySelfieLight: a selfie look picked on the front camera also writes its capture
    ///   light. Selfie-aware Auto Optimize passes false — it already merged the preset's
    ///   light into AO's targets with AO's exposure/WB authoritative.
    func setActiveLook(_ look: CreativeLook, owner: LookOwner = .auto, applySelfieLight: Bool = true) {
        guard CreativeLookCatalog.isKnown(look.id) else {
            clampMessages.append("Look couldn’t apply")
            return
        }
        var copy = look
        if copy.intensity == nil { copy.intensity = CreativeLookCatalog.defaultIntensity }
        let changed = activeCreativeLook?.id != copy.id
        activeCreativeLook = copy
        // Tuning a recipe's look does not make it a hand-picked one: the next recipe still clears it.
        if changed || owner != .user || activeLookOwner != .recipe { activeLookOwner = owner }
        applyNotes.append(
            String(format: "Look “\(copy.displayName)” @ %.0f%% — baking preview & still.", copy.resolvedIntensity * 100)
        )
        // Selfie look picked on the front camera → also set its capture light (not on intensity drags).
        if changed, applySelfieLight, isFront, let preset = SelfiePresets.preset(lookId: copy.id) {
            selfieLightTask?.cancel()
            selfieLightTask = Task { @MainActor [weak self] in
                await self?.applySelfiePreset(preset, switchToFront: false, setLook: false)
            }
        }
    }

    func clearActiveLook() {
        activeCreativeLook = nil
        activeLookOwner = nil
    }

    /// Write the HSL grade. Clamps to the user-dial range.
    func setColorGrade(_ grade: ColorGrade, owner: LookOwner = .user) {
        let next = grade.clamped()
        colorGrade = next
        colorGradeOwner = next.isIdentity ? nil : owner
    }

    /// Slider write for one channel. Keeps the other two.
    func setColorGradeChannel(
        hueDegrees: Double? = nil,
        saturation: Double? = nil,
        luminosity: Double? = nil
    ) {
        var next = colorGrade
        if let hueDegrees { next.hueDegrees = hueDegrees }
        if let saturation { next.saturation = saturation }
        if let luminosity { next.luminosity = luminosity }
        setColorGrade(next, owner: .user)
    }

    func clearColorGrade() {
        colorGrade = .identity
        colorGradeOwner = nil
    }

    private var livePreviewSettings: LivePreviewSettings {
        LivePreviewSettings(look: activeCreativeLook, grade: colorGrade)
    }

    /// Back to the raw finder as soon as there is nothing left to render.
    private func clearLivePreviewIfIdle() {
        if livePreviewSettings.isIdentity { livePreview.image = nil }
    }

    /// Render this finder frame with the look and grade the still will get.
    private func refreshLivePreview(_ pixelBuffer: CVPixelBuffer) {
        let settings = livePreviewSettings
        guard !settings.isIdentity else { return }
        let now = CACurrentMediaTime()
        let interval = LivePreviewRenderer.frameInterval(thermalState: ProcessInfo.processInfo.thermalState)
        guard !livePreviewInFlight, now - lastLivePreviewAt >= interval else { return }
        lastLivePreviewAt = now
        livePreviewInFlight = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let image = LivePreviewRenderer.image(from: pixelBuffer, settings: settings)
            await MainActor.run {
                guard let self else { return }
                self.livePreviewInFlight = false
                // Drop a frame that lost its settings, or its feed, while rendering.
                guard !self.livePreviewSettings.isIdentity, !self.videoDataOutputRemovedForMovie else {
                    self.livePreview.image = nil
                    return
                }
                if let image { self.livePreview.image = image }
            }
        }
    }

    /// Re-labels who owns the active look (e.g. a Recommend apply whose look was
    /// forced by the utterance). No-op when no look is active.
    func markActiveLookOwner(_ owner: LookOwner) {
        guard activeCreativeLook != nil else { return }
        activeLookOwner = owner
    }

    func supportsLens(_ lens: LensChoice) -> Bool {
        let pos: AVCaptureDevice.Position = isFront ? .front : .back
        let type: AVCaptureDevice.DeviceType = {
            switch lens {
            case .ultraWide: return .builtInUltraWideCamera
            case .wide: return .builtInWideAngleCamera
            case .tele: return .builtInTelephotoCamera
            }
        }()
        let disc = AVCaptureDevice.DiscoverySession(
            deviceTypes: [type],
            mediaType: .video,
            position: pos
        )
        return !disc.devices.isEmpty
    }

    func selectLens(_ lens: LensChoice) {
        let name: String = {
            switch lens {
            case .ultraWide: return "ultrawide"
            case .wide: return "wide"
            case .tele: return "tele"
            }
        }()
        if switchCameraDevice(name) {
            selectedLens = lens
        }
    }

    /// When false, photo delegate skips Creative Look bake (probe / vision frames).
    private var bakeLookOnNextCapture = true
    /// Metadata snapshotted at shutter time and stamped after any look/HSL bake.
    private var pendingCaptureMetadata: ProTuneCaptureMetadata?
    /// Session-queue flag to reject overlapping capturePhoto calls.

    func capturePhoto(bakeLook: Bool = true, metadata: ProTuneCaptureMetadata? = nil) async throws -> Data {
        guard mediaMode == .photo else { throw CamError.videoModeStillCapture }
        beginExposureUse()
        defer { endExposureUse() }
        bakeLookOnNextCapture = bakeLook
        pendingCaptureMetadata = metadata ?? ProTuneCaptureMetadata.cameraOnly(session: self)
        let mirror = isFront && mirrorFrontPhotos
        let rotation = currentCaptureRotationAngle()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            queue.async { [weak self] in
                guard let self else { cont.resume(throwing: CamError.noDevice); return }
                guard self.session.isRunning else {
                    cont.resume(throwing: CamError.captureFailed)
                    return
                }
                guard !self.photoOutput.connections.isEmpty else {
                    cont.resume(throwing: CamError.badOutput)
                    return
                }
                Task { @MainActor in self.photoCont = cont }
                let settings = AVCapturePhotoSettings()
                // Must match photoOutput.maxPhotoQualityPrioritization or AVFoundation aborts (SIGABRT).
                settings.photoQualityPrioritization = self.photoOutput.maxPhotoQualityPrioritization
                if #available(iOS 16.0, *) {
                    let dims = self.photoOutput.maxPhotoDimensions
                    if dims.width > 0, dims.height > 0 {
                        settings.maxPhotoDimensions = dims
                    }
                }
                if self.photoOutput.supportedFlashModes.contains(self.flash.av) {
                    settings.flashMode = self.flash.av
                }
                Self.setRotation(rotation, on: self.photoOutput)
                Self.setMirroring(mirror, on: self.photoOutput)
                self.photoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
    }


    func captureProbeFrame() async throws -> Data {
        // Prefer a silent viewfinder frame — no shutter sound, no flash.
        // Waits briefly for the first live frame, then gives up quietly.
        if let jpeg = viewfinderJPEG() { return jpeg }
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 150_000_000)
            try Task.checkCancellation()
            if let jpeg = viewfinderJPEG() { return jpeg }
        }
        throw CamError.noFrame
    }

    /// Latest viewfinder frame + presentation timestamp, or nil if the camera
    /// isn't streaming yet. Serialized on `videoQueue`.
    func latestFrame() -> (buffer: CVPixelBuffer, timestamp: CMTime)? {
        videoQueue.sync { latestProbeFrame }
    }

    /// Latest viewfinder frame as a small JPEG, or nil if the camera isn't streaming yet.
    /// Called from Tasks; pixel buffer is retained/released on `videoQueue`.
    private func viewfinderJPEG(maxDimension: CGFloat = 768, quality: CGFloat = 0.6) -> Data? {
        guard let pixelBuffer = latestFrame()?.buffer else { return nil }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        let longest = max(extent.width, extent.height)
        let scaled: CIImage
        if longest > maxDimension {
            let s = maxDimension / longest
            scaled = ciImage.transformed(by: CGAffineTransform(scaleX: s, y: s))
        } else {
            scaled = ciImage
        }
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: quality)
    }

    func refreshReadouts() {
        guard let device = input?.device else { return }
        // Before the session is running exposureDuration can be an invalid CMTime (NaN seconds);
        // keep the last good readout instead of publishing NaN to the dial views.
        exposureSeconds = CameraValues.exposure(CMTimeGetSeconds(device.exposureDuration), fallback: exposureSeconds)
        iso = CameraValues.iso(device.iso, fallback: iso)
        evBias = CameraValues.evBias(device.exposureTargetBias, fallback: evBias)
    }

    var readoutLine: String {
        let f = apertureGuidance.map { " · \($0)" } ?? ""
        return "\(captureMode.shortLabel)\(f) · \(RecipeCameraMapper.formatShutter(exposureSeconds)) · ISO \(RecipeCameraMapper.formatISO(iso))"
    }

    /// Reads the live device state back after an apply — the verify step
    /// compares this against what the solver asked for.
    func readbackState() -> DeviceReadback {
        guard let device = input?.device else { return .unknown }
        let exposureMode: String = {
            switch device.exposureMode {
            case .custom: return "custom"
            case .locked: return "locked"
            case .autoExpose: return "autoExpose"
            case .continuousAutoExposure: return "continuousAutoExposure"
            @unknown default: return "unknown"
            }
        }()
        let focusMode: String = {
            switch device.focusMode {
            case .locked: return "locked"
            case .autoFocus: return "autoFocus"
            case .continuousAutoFocus: return "continuousAutoFocus"
            @unknown default: return "unknown"
            }
        }()
        return DeviceReadback(
            exposureMode: exposureMode,
            exposureDuration: CMTimeGetSeconds(device.exposureDuration),
            iso: device.iso,
            focusMode: focusMode,
            lensDeviceType: device.deviceType.rawValue,
            exposureTargetOffset: device.exposureTargetOffset
        )
    }

    /// Current white-balance gains (for HDR bracket consistency). Nil without a device.
    func currentWhiteBalanceGains() -> (red: Double, green: Double, blue: Double)? {
        guard let device = input?.device else { return nil }
        let g = device.deviceWhiteBalanceGains
        return (Double(g.redGain), Double(g.greenGain), Double(g.blueGain))
    }

    /// Current white-balance color temperature estimate (Kelvin), for Phase 3
    /// override-delta telemetry. Nil without a device.
    func currentWhiteBalanceKelvin() -> Float? {
        currentWhiteBalanceTemperatureAndTint()?.temperature
    }

    /// Live white-balance temperature (Kelvin) and tint. Nil without a device.
    func currentWhiteBalanceTemperatureAndTint() -> (temperature: Float, tint: Float)? {
        guard let device = input?.device else { return nil }
        let values = device.temperatureAndTintValues(for: device.deviceWhiteBalanceGains)
        return (values.temperature, values.tint)
    }

    /// Camera dial snapshot written into saved-photo metadata.
    func captureMetadataCamera() -> ProTuneCaptureMetadata.Camera {
        let wb = currentWhiteBalanceTemperatureAndTint()
        let gains = currentWhiteBalanceGains()
        return ProTuneCaptureMetadata.Camera(
            iso: iso,
            shutterSeconds: exposureSeconds,
            exposureBiasEV: evBias,
            whiteBalanceTemperature: wb?.temperature,
            whiteBalanceTint: wb?.tint,
            whiteBalanceRedGain: gains?.red,
            whiteBalanceGreenGain: gains?.green,
            whiteBalanceBlueGain: gains?.blue,
            zoomFactor: zoomFactor,
            lens: selectedLens.rawValue,
            flashMode: flash.rawValue,
            exposureLocked: exposureLocked,
            focusLocked: focusLocked,
            whiteBalanceLocked: whiteBalanceLocked,
            frontCamera: isFront
        )
    }

    /// Field of view of the active format, in degrees (for px/rad conversions).
    func activeFieldOfViewDegrees() -> Double? {
        guard let device = input?.device else { return nil }
        let fov = Double(device.activeFormat.videoFieldOfView)
        return fov > 0 ? fov : nil
    }

    /// Width (px) of the active video frame — the reference width the solver's
    /// motion speeds are expressed in.
    var videoFrameWidth: Double? {
        guard let device = input?.device else { return nil }
        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        return dims.width > 0 ? Double(dims.width) : nil
    }

    /// Metering snapshot for the scene sensor: current exposure state before
    /// the solver writes custom exposure. Uses the top-level `MeteringSample`
    /// (SceneFeatures.swift) so the sensor and controller share one type.
    func meteringSample() -> MeteringSample {
        refreshReadouts()
        let device = input?.device
        let rb = readbackState()
        return MeteringSample(
            exposureSeconds: exposureSeconds > 0 ? exposureSeconds : nil,
            iso: iso > 0 ? iso : nil,
            aperture: device.map { Float($0.lensAperture) },
            exposureTargetOffset: rb.exposureTargetOffset,
            wasCustom: rb.exposureMode == "custom",
            fieldOfViewDegrees: activeFieldOfViewDegrees(),
            fullFrameWidthPx: videoFrameWidth,
            isFrontCamera: isFront
        )
    }

    // MARK: - Phase 1: closed-loop exposure (converge → plan → verify)

    /// Metered exposure product from a converged AE state.
    struct AEConvergeResult {
        var exposureSeconds: Double
        var iso: Float
        var timedOut: Bool
        /// When convergence finished — the controller requires the sensor
        /// snapshot's frame timestamp to be later than this (frames exposed
        /// under a previous run's custom exposure must not anchor `E_auto`).
        var convergedAt: Date = Date()
        /// `exposureSeconds × iso` — the anchor for the exposure planner.
        var eAuto: Double { exposureSeconds * Double(iso) }
        /// Meter residual at the end of the wait (− = darker than AE target).
        var exposureTargetOffset: Float = 0
        /// True when the device was still hunting at the end of the wait.
        var isAdjustingExposure: Bool = false
    }

    /// Meters from a converged auto state, before sensing.
    ///
    /// Switches the device to `.continuousAutoExposure` at zero bias — this
    /// also clears any stale custom-exposure lock a previous run left behind
    /// — then waits until `!isAdjustingExposure &&
    /// abs(exposureTargetOffset) < 0.15 EV`, with a ~1 s timeout. On
    /// timeout it proceeds anyway; the caller tracks `ae_converge_timeout`.
    ///
    /// Never blocks the capture queue: the waits yield the actor between polls.
    /// - Parameter recentersMeter: false keeps the point the user or the recipe meters on.
    func convergeAutoExposure(
        timeoutNanoseconds: UInt64 = AEConvergencePolicy.timeoutNanoseconds,
        recentersMeter: Bool = true
    ) async throws -> AEConvergeResult {
        guard let device = input?.device else {
            return AEConvergeResult(
                exposureSeconds: exposureSeconds, iso: iso, timedOut: true,
                exposureTargetOffset: 0, isAdjustingExposure: false)
        }
        configure(device) {
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            // Reset the metering point to frame center so E_auto is metered
            // from a known point: a stale face/spot POI from a previous run
            // would bias the convergence and double-count the face EV that
            // is applied after custom exposure. Face stays the *focus* point
            // only.
            if recentersMeter, device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5)
            }
            let zeroBias = min(max(Float(0), capabilities.minEV), capabilities.maxEV)
            device.setExposureTargetBias(zeroBias, completionHandler: nil)
        }
        exposureLocked = false

        let deadline = Date().addingTimeInterval(Double(timeoutNanoseconds) / 1_000_000_000)
        var converged = false
        var lastOffset: Float = 0
        var lastAdjusting = false
        while Date() < deadline {
            try Task.checkCancellation()
            guard let device = input?.device else { break }
            lastOffset = device.exposureTargetOffset
            lastAdjusting = device.isAdjustingExposure
            if AEConvergencePolicy.isConverged(
                isAdjustingExposure: lastAdjusting, offset: lastOffset) {
                converged = true
                break
            }
            try? await Task.sleep(nanoseconds: AEConvergencePolicy.pollNanoseconds)
        }
        refreshReadouts()
        if let device = input?.device {
            lastOffset = device.exposureTargetOffset
            lastAdjusting = device.isAdjustingExposure
        }
        return AEConvergeResult(
            exposureSeconds: exposureSeconds, iso: iso, timedOut: !converged,
            exposureTargetOffset: lastOffset, isAdjustingExposure: lastAdjusting)
    }

    /// Closed-loop verify + correct after a custom-exposure apply.
    struct ExposureVerifyResult {
        /// Final `offset − targetEV`, in stops (+ means over — brighter than
        /// target; − means under). Same sign convention as
        /// `ExposurePlanner.Plan.residualEV`.
        var residualEV: Double
        var iterations: Int
        var clamped: Bool
        /// Error measured before any correction, in stops.
        var initialError: Double
        /// False when the device wasn't in custom mode — nothing to verify.
        var verified: Bool
        /// Correction writes that changed ISO. Default 0 keeps existing
        /// test spies compiling; production maps the loop result.
        var isoCorrections: Int = 0
        /// Correction writes that changed shutter.
        var shutterCorrections: Int = 0
    }

    /// Closed-loop verify + correct after a custom-exposure apply.
    ///
    /// Awaits the exact write each iteration issues (tracked by epoch in
    /// `issueExposureWrite` — never a timestamp left over from an earlier
    /// write), settles `2 × max(activeVideoMaxFrameDuration, exposureDuration)`
    /// (≤ 1.2 s) for the meter to catch up, then reads `exposureTargetOffset`.
    /// While |offset − targetEV| > 0.15 EV it corrects per the recipe's
    /// `priority` (A6), with at most `maxIterations` correction writes.
    /// The loop itself lives in `ExposureVerifyLoop` (unit-testable via the
    /// `ExposureWriteClock` seam); this is the thin device-backed entry point.
    func verifyExposure(
        targetEV: Double,
        priority: ExposurePlanner.Priority?,
        shutterCapSeconds: Double?,
        maxIterations: Int = 2
    ) async -> ExposureVerifyResult {
        // Normally a no-op: applyPhoneTargets awaited its writes before verify
        // started. Covers fire-and-forget issuers (dial taps) otherwise.
        await awaitInFlightExposureWrite()
        verifyResetEpoch = resetEpoch
        defer { verifyResetEpoch = nil }
        let r = await ExposureVerifyLoop.run(
            targetEV: targetEV, priority: priority,
            shutterCapSeconds: shutterCapSeconds,
            maxIterations: maxIterations, clock: self)
        refreshReadouts()
        return ExposureVerifyResult(
            residualEV: r.residualEV, iterations: r.iterations,
            clamped: r.clamped, initialError: r.initialError,
            verified: r.verified,
            isoCorrections: r.isoCorrections,
            shutterCorrections: r.shutterCorrections)
    }

    // MARK: - ExposureWriteClock (A1 test seam)

    /// Device-backed `ExposureWriteClock`: issue-write → await sync → settle →
    /// read offset. The verify loop (`ExposureVerifyLoop.run`) drives these;
    /// tests substitute a fake device.
    func issueWrite(durationSeconds: Double, iso: Float) async -> CMTime {
        guard CameraValues.finitePositive(durationSeconds) != nil, CameraValues.finitePositive(iso) != nil else { return .invalid }
        // The verify loop's run was reset ("Reset camera") — no more corrections.
        if let fence = verifyResetEpoch, fence != resetEpoch { return .invalid }
        let limits = input.map { liveExposureLimits($0.device) } ?? capabilityLimits
        let c = ExposureClamp.clamp(durationSeconds: durationSeconds, iso: iso, limits: limits)
        let d = c.durationSeconds
        let i = c.iso
        // No clamp banners here: corrections are internal; the loop reports
        // `clamped` and the controller turns it into a single verify note.
        let epoch = resetEpoch
        let sync = await issueExposureWrite(
            duration: CMTime(seconds: d, preferredTimescale: 1_000_000), iso: i)
        guard resetEpoch == epoch else { return .invalid } // "Reset camera" won
        exposureLocked = true
        exposureSeconds = CameraValues.exposure(d, fallback: exposureSeconds)
        self.iso = CameraValues.iso(i, fallback: self.iso)
        return sync
    }

    func settleAfterWrite(exposureDurationSeconds: Double) async {
        // ~2 frames at the active frame duration; in dim scenes the frame
        // duration is the shutter itself (1/8 s+), not 1/30 s. Bounded ≤ 1.2 s.
        let frame = activeVideoMaxFrameDurationSeconds()
        let wait = min(2 * max(frame, exposureDurationSeconds), 1.2)
        guard wait > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
    }

    func readExposureOffset() -> Float? {
        guard let device = input?.device, device.exposureMode == .custom else { return nil }
        return device.exposureTargetOffset
    }

    func currentExposure() -> (shutterSeconds: Double, iso: Float) {
        if let device = input?.device {
            let s = CMTimeGetSeconds(device.exposureDuration)
            if s.isFinite, s > 0, device.iso.isFinite, device.iso > 0 { return (s, device.iso) }
        }
        return (exposureSeconds, iso)
    }

    var isoRange: ClosedRange<Float> {
        let l = input.map { liveExposureLimits($0.device) } ?? capabilityLimits
        return l.minISO...max(l.maxISO, l.minISO)
    }
    var shutterRange: ClosedRange<Double> {
        let l = input.map { liveExposureLimits($0.device) } ?? capabilityLimits
        return l.minShutterSeconds...max(l.maxShutterSeconds, l.minShutterSeconds)
    }

    /// Published-capability limits (fallback when no device is attached).
    private var capabilityLimits: ExposurePlanner.DeviceLimits {
        ExposurePlanner.DeviceLimits(
            minShutterSeconds: capabilities.minExposureSeconds,
            maxShutterSeconds: capabilities.maxExposureSeconds,
            minISO: capabilities.minISO,
            maxISO: capabilities.maxISO)
    }

    /// Limits of the device's CURRENT active format (front and back differ, and
    /// a frame-rate / format change moves them).
    private func liveExposureLimits(_ device: AVCaptureDevice) -> ExposurePlanner.DeviceLimits {
        let f = device.activeFormat
        let minS = CMTimeGetSeconds(f.minExposureDuration)
        let maxS = CMTimeGetSeconds(f.maxExposureDuration)
        let fallback = capabilityLimits
        return ExposurePlanner.DeviceLimits(
            minShutterSeconds: minS.isFinite && minS > 0 ? minS : fallback.minShutterSeconds,
            maxShutterSeconds: maxS.isFinite && maxS > 0 ? maxS : fallback.maxShutterSeconds,
            minISO: f.minISO.isFinite && f.minISO > 0 ? f.minISO : fallback.minISO,
            maxISO: f.maxISO.isFinite && f.maxISO > 0 ? f.maxISO : fallback.maxISO)
    }

    /// Live exposure limits for the planner (current device, current format).
    func currentExposureLimits() -> ExposurePlanner.DeviceLimits {
        input.map { liveExposureLimits($0.device) } ?? capabilityLimits
    }

    // MARK: - P0 safety rails (front-cam AO black)

    /// True when the photo output can fire a front (Retina / screen) flash.
    var supportsFrontFlash: Bool {
        isFront && photoOutput.supportedFlashModes.contains(.on)
    }

    /// (b)/(c) Back to continuous auto exposure + continuous auto focus, zero
    /// bias, nothing locked. Used on every session (re)start.
    ///
    /// The AO darkening guard passes `preservingFocus: true`: it reverts the
    /// run's *exposure* only (see `SessionRestartPolicy.stateAfterGuardRevert`).
    /// The focus mode, lock and point the run applied stay in effect — the
    /// guard never measured focus, and wiping it silently dropped the applied
    /// recipe's focus decision (Sharp and in Focus's locked single point).
    ///
    /// A nil `reason` records no `camera_exposure_reset` event (recipe baseline).
    func resetToContinuousAuto(reason: String?, preservingFocus: Bool = false) {
        guard let device = input?.device else { return }
        let prevExposure: SessionRestartPolicy.ExposureMode
        switch device.exposureMode {
        case .custom: prevExposure = .custom
        case .locked: prevExposure = .locked
        case .autoExpose: prevExposure = .autoExpose
        default: prevExposure = .continuousAuto
        }
        let prevFocus: SessionRestartPolicy.FocusMode = device.focusMode == .locked ? .locked : .continuousAuto
        let previous = SessionRestartPolicy.State(
            exposureMode: prevExposure,
            focusMode: prevFocus,
            exposureBias: device.exposureTargetBias,
            exposureLocked: exposureLocked, focusLocked: focusLocked)
        let target = preservingFocus
            ? SessionRestartPolicy.stateAfterGuardRevert(previous: previous)
            : SessionRestartPolicy.stateAfterRestart(previous: previous)
        configure(device) {
            if device.isExposureModeSupported(.continuousAutoExposure) {
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5)
                }
                device.exposureMode = .continuousAutoExposure
            }
            let bias = min(max(target.exposureBias, device.minExposureTargetBias), device.maxExposureTargetBias)
            device.setExposureTargetBias(bias, completionHandler: nil)
            if !preservingFocus, device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
        }
        exposureLocked = target.exposureLocked
        focusLocked = target.focusLocked
        if !preservingFocus { focusPoint = nil }
        evBias = target.exposureBias
        if captureMode != .auto { captureMode = .auto }
        guard let reason else { return }
        Analytics.shared.track("camera_exposure_reset", props: [
            "reason": reason,
            "front": isFront ? "1" : "0",
            "focus_preserved": preservingFocus ? "1" : "0",
        ])
    }

    // MARK: - Reset camera (user)

    /// Snapshot of what "Reset camera" looks at (see `CameraResetPlan`).
    var resetState: CameraResetState {
        let device = input?.device
        return CameraResetState(
            exposureLocked: exposureLocked,
            focusLocked: focusLocked,
            whiteBalanceLocked: whiteBalanceLocked,
            customExposure: device.map { $0.exposureMode == .custom } ?? false,
            exposureBias: evBias,
            captureMode: captureMode,
            focusPoint: focusPoint,
            lens: selectedLens,
            zoomFactor: device.map { Double($0.videoZoomFactor) } ?? CameraDefaults.zoomFactor,
            lensPosition: lensPosition,
            flash: flash,
            torchOn: torchOn,
            lowLightBoostOn: lowLightBoostOn,
            videoHDROn: videoHDROn,
            preferredFrameRate: preferredFrameRate,
            subjectAreaMonitoring: monitorSubjectArea,
            activeLookId: activeCreativeLook?.id,
            activeLookOwner: activeLookOwner,
            lookIntensity: activeCreativeLook?.resolvedIntensity ?? CameraDefaults.lookIntensity,
            colorGrade: colorGrade,
            previewLUTId: previewLUTId,
            hasPendingBracket: pendingBracket != nil,
            appliedRecipeId: appliedRecipeId,
            appliedRecipeTitle: appliedRecipeTitle,
            clampMessages: clampMessages,
            applyNotes: applyNotes,
            optimizeReason: optimizeReason,
            apertureGuidance: apertureGuidance,
            simulatedApertureCoach: simulatedApertureCoach,
            isFront: isFront,
            showGrid: showGrid,
            mirrorFrontPhotos: mirrorFrontPhotos)
    }

    /// True when the camera differs from its defaults (a reset would change something).
    var isModifiedFromDefaults: Bool { CameraResetPlan.isModified(resetState) }

    /// "Reset camera": back to the app's defaults in one step. Extends the
    /// #165 restart reset (`resetToContinuousAuto`: continuous AE/AF, zero
    /// bias, nothing locked) with continuous auto white balance, centered
    /// focus/exposure point, 1× wide lens, flash off, torch off, low-light
    /// boost / video HDR / frame rate back to device defaults, no look /
    /// LUT / recipe / bracket, and cleared status messages.
    ///
    /// Keeps camera position (front/back), the grid and mirror preferences.
    /// In-flight session work (custom exposure writes, the AO verify loop,
    /// the WB-lock-after-AE wait, a selfie look's capture light) is fenced by
    /// `resetEpoch` and drops its writes. The caller cancels the AO run /
    /// cloud refine / voice intent (`AutoOptimizeController.handleUserReset`).
    func resetToDefaults(reason: String = "user_reset") {
        let before = resetState
        resetEpoch &+= 1
        releaseRecipeExposure()
        selfieLightTask?.cancel()
        selfieLightTask = nil
        writeResetState(CameraResetPlan.reset(before), before: before, reason: reason)

        Analytics.shared.track("camera_reset", props: [
            "reason": reason,
            "front": isFront ? "1" : "0",
            "was_locked": (before.exposureLocked || before.focusLocked) ? "1" : "0",
            "had_look": before.activeLookId == nil ? "0" : "1",
            "had_recipe": before.appliedRecipeId == nil ? "0" : "1",
            "flash": before.flash.rawValue,
        ])
    }

    /// Writes a `CameraResetPlan` state to the device and the published state.
    /// Shared by "Reset camera" and the recipe baseline.
    private func writeResetState(_ target: CameraResetState, before: CameraResetState, reason: String?) {
        if let device = input?.device {
            // A recipe's format hint left the session on `.inputPriority`.
            let wantPreset: AVCaptureSession.Preset = mediaMode == .video ? .high : .photo
            if session.sessionPreset != wantPreset, session.canSetSessionPreset(wantPreset) {
                session.beginConfiguration()
                session.sessionPreset = wantPreset
                session.commitConfiguration()
                updateCapabilities(device)
            }
        }
        // Back camera on another lens (UW / Tele) → the default wide lens.
        if !isFront, let device = input?.device, device.deviceType != .builtInWideAngleCamera {
            _ = switchCameraDevice("wide")
        }
        resetActiveDevice(reason: reason, clearsFrameRate: before.preferredFrameRate != nil)
        setSubjectAreaMonitoring(false)

        // Published session state = the plan (also when no device, e.g. tests).
        exposureLocked = target.exposureLocked
        focusLocked = target.focusLocked
        whiteBalanceLocked = target.whiteBalanceLocked
        evBias = target.exposureBias
        captureMode = target.captureMode
        focusPoint = target.focusPoint
        selectedLens = target.lens
        zoomFactor = target.zoomFactor
        if input?.device == nil {
            lensLabel = "1×"
            minZoomFactor = 1
            maxZoomFactor = 1
        }
        lensPosition = target.lensPosition
        flash = target.flash
        showGrid = target.showGrid
        flashOverride = nil
        gridOverride = nil
        torchOn = target.torchOn
        lowLightBoostOn = target.lowLightBoostOn
        videoHDROn = target.videoHDROn
        preferredFrameRate = target.preferredFrameRate
        monitorSubjectArea = target.subjectAreaMonitoring
        if target.activeLookId == nil {
            activeCreativeLook = nil
            livePreview.image = nil
        }
        activeLookOwner = target.activeLookOwner
        colorGrade = target.colorGrade
        colorGradeOwner = nil
        previewLUTId = target.previewLUTId
        pendingBracket = nil
        appliedRecipeId = target.appliedRecipeId
        appliedRecipeTitle = target.appliedRecipeTitle
        clampMessages = target.clampMessages
        applyNotes = target.applyNotes
        recipeNotice = nil
        optimizeReason = target.optimizeReason
        apertureGuidance = target.apertureGuidance
        simulatedApertureCoach = target.simulatedApertureCoach
        refreshReadouts()
    }

    /// The active lens back to auto exposure, focus and white balance, 1× zoom, light off.
    /// Each lens keeps its own dials, so a recipe also calls this after switching lens.
    private func resetActiveDevice(reason: String?, clearsFrameRate: Bool) {
        // #165 restart reset: continuous AE/AF, zero bias, nothing locked,
        // exposure point centered, capture mode Auto.
        resetToContinuousAuto(reason: reason)
        if let device = input?.device {
            configure(device) {
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = CameraDefaults.pointOfInterest
                }
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
                let z = CGFloat(CameraZoomPolicy.clamp(
                    CameraDefaults.zoomFactor,
                    min: Double(device.minAvailableVideoZoomFactor),
                    max: Double(device.maxAvailableVideoZoomFactor)
                ))
                device.videoZoomFactor = z
                if device.hasTorch, device.torchMode != .off, device.isTorchModeSupported(.off) {
                    device.torchMode = .off
                }
                if device.isLowLightBoostSupported {
                    device.automaticallyEnablesLowLightBoostWhenAvailable = CameraDefaults.lowLightBoost
                }
                if device.activeFormat.isVideoHDRSupported, !device.automaticallyAdjustsVideoHDREnabled {
                    device.automaticallyAdjustsVideoHDREnabled = true
                }
                if clearsFrameRate {
                    // .invalid restores the active format's default frame durations.
                    device.activeVideoMinFrameDuration = .invalid
                    device.activeVideoMaxFrameDuration = .invalid
                }
            }
            lensLabel = Self.label(for: device.deviceType)
            publishZoomState(from: device)
        }
    }

    /// Mean luma (0…1, gamma-encoded) of the latest preview frame, or nil when
    /// no frame has arrived. Cheap: a 64 px downsample + histogram.
    func measuredPreviewLuma() -> Double? {
        guard let pb = latestFrame()?.buffer,
              let small = FrameDownsampler.downsample(pb, maxLongSide: 64),
              let (bins, _) = LuminanceHistogram.compute(small),
              bins.count == 256 else { return nil }
        return Double(LuminanceStats.fromHistogram(bins: bins).mean)
    }

    /// Active video max frame duration in seconds; 1/30 s when unavailable.
    private func activeVideoMaxFrameDurationSeconds() -> Double {
        guard let device = input?.device else { return 1 / 30 }
        let s = CMTimeGetSeconds(device.activeVideoMaxFrameDuration)
        return s > 0 ? s : 1 / 30
    }

    private func configure(_ device: AVCaptureDevice, _ block: () throws -> Void) {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            try block()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    enum CamError: LocalizedError {
        case noDevice, badInput, badOutput, captureFailed, noFrame
        case videoModeStillCapture, recordingFailed, recordingUnavailable
        var errorDescription: String? {
            switch self {
            case .noDevice: return "No camera available."
            case .badInput: return "Could not open camera input."
            case .badOutput: return "Could not configure photo output."
            case .captureFailed: return "Capture failed — try again"
            case .noFrame: return "Camera preview not ready yet."
            case .videoModeStillCapture: return "Switch to Photo to take a still."
            case .recordingFailed: return "Recording failed — try again"
            case .recordingUnavailable: return "Video recording is not available on this camera."
            }
        }
    }
}

/// CameraSession is the production `ExposureWriteClock` (A1 seam).
extension CameraSession: ExposureWriteClock {}

/// Focus/exposure-point policy (Part 0.1).
///
/// `convergeAutoExposure` resets the exposure point of interest to frame
/// center so E_auto is metered from a known point. Auto Optimize's apply path
/// must then move focus ONLY — if it also moved the exposure point to the
/// face/subject, `verifyExposure` would meter at the face and the correction
/// could cancel the backlit +0.7 EV (or double it to +1.4). Tap-to-focus and
/// manual controls keep the historical behavior (both points move).
///
/// Unit-tested — this is the seam that proves the apply path never changes
/// the exposure point of interest (CameraSession itself can't be unit-driven
/// without a capture device).
enum FocusPointPolicy {
    enum Path {
        /// `applyPhoneTargets` (Auto Optimize / voice apply).
        case autoOptimizeApply
        /// User tapped the preview.
        case tapToFocus
        /// Manual controls (dials sheet recenter, etc.).
        case manualControl
    }

    /// Whether a focus call from the given path may move the exposure POI.
    static func setsExposurePoint(for path: Path) -> Bool {
        switch path {
        case .autoOptimizeApply: return false
        case .tapToFocus, .manualControl: return true
        }
    }
}

/// Pure policy for the exposure seam: EV bias is folded into the ISO solve when
/// custom shutter/ISO was written in the same apply; programming a bias on top
/// would fight the solve (and the old `setEV` even reset the exposure mode).
/// Unit-tested — this is the seam that proves `setEV` is never called after
/// `setCustom` in one apply.
enum ExposureApplyPolicy {
    /// Returns the bias to program via `setEV`, or nil to skip the call.
    static func evBiasToProgram(evRaw: String?, wroteCustomExposure: Bool) -> Float? {
        guard !wroteCustomExposure else { return nil }
        guard let raw = evRaw else { return nil }
        return RecipeCameraMapper.parseEV(raw)
    }

    /// `apply(recipe:)` variant — same rule from mapped dial values.
    static func wroteCustomExposure(shutter: Double?, iso: Float?, supported: Bool) -> Bool {
        guard supported else { return false }
        return shutter != nil || iso != nil
    }
}

/// Live device state read back after an apply (verify step).
struct DeviceReadback: Equatable {
    var exposureMode: String
    var exposureDuration: Double
    var iso: Float
    var focusMode: String
    var lensDeviceType: String
    var exposureTargetOffset: Float

    static let unknown = DeviceReadback(
        exposureMode: "unknown",
        exposureDuration: 0,
        iso: 0,
        focusMode: "unknown",
        lensDeviceType: "unknown",
        exposureTargetOffset: 0
    )
}

extension CameraSession {
    /// Still look bake on a background task (never the main thread).
    nonisolated static func bakeOffMain(
        _ data: Data,
        look: CreativeLook?,
        grade: ColorGrade = .identity
    ) async -> Data {
        await Task.detached(priority: .userInitiated) {
            var out = data
            if let look, look.resolvedIntensity > 0 {
                out = CreativeLookEngine.shared.bakeJPEG(out, look: look)
            }
            if !grade.isIdentity {
                out = ColorGradeEngine.shared.bakeJPEG(out, grade: grade)
            }
            return out
        }.value
    }

    /// `selfie_bake` timing event: look id, wall time, output size, camera, and whether the bake
    /// was kept (`baked` 0 means it failed or was dropped and the original JPEG was used).
    /// No pixels, no face data.
    static func trackSelfieBake(look: CreativeLook, data: Data, seconds: Double, front: Bool, baked: Bool) {
        let longEdge: Int = {
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return 0 }
            let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
            return max(w, h)
        }()
        Analytics.shared.track("selfie_bake", props: [
            "look_id": look.id,
            "bake_ms": "\(Int((seconds * 1000).rounded()))",
            "long_edge_px": "\(longEdge)",
            "front": front ? "1" : "0",
            "baked": baked ? "1" : "0",
        ])
    }
}

extension CameraSession: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        Task { @MainActor in
            let cont = photoCont
            photoCont = nil
            // Snapshot capture metadata before any await. A later shutter can
            // overwrite `pendingCaptureMetadata` while this bake is in flight.
            let metadata = self.pendingCaptureMetadata ?? ProTuneCaptureMetadata.cameraOnly(session: self)
            self.pendingCaptureMetadata = nil
            if let error { cont?.resume(throwing: error); return }
            guard let data = photo.fileDataRepresentation() else {
                cont?.resume(throwing: CamError.captureFailed); return
            }
            // Snapshot the look and camera before any await, so a look change or camera flip
            // mid-bake can't leak in.
            let look = self.bakeLookOnNextCapture ? self.activeCreativeLook : nil
            let grade = self.colorGrade
            let front = self.isFront
            self.bakeLookOnNextCapture = true
            let shouldBakeLook = look.map { $0.resolvedIntensity > 0 } ?? false
            let shouldBakeGrade = !grade.isIdentity
            let out: Data
            if (shouldBakeLook || shouldBakeGrade),
               CameraLifecyclePolicy.shouldStartStillBake(
                   appPhase: CameraLifecyclePolicy.Phase(UIApplication.shared.applicationState)) {
                // Bake off the main thread: selfie looks run Vision + a full-resolution render
                // and a JPEG re-encode, which used to freeze the camera UI on every shot.
                let watch = BackgroundEntryWatch()
                let started = CFAbsoluteTimeGetCurrent()
                let baked = await Self.bakeOffMain(data, look: shouldBakeLook ? look : nil, grade: grade)
                let seconds = CFAbsoluteTimeGetCurrent() - started
                // GPU work isn't allowed in the background: drop a bake that ran into it.
                let keep = CameraLifecyclePolicy.keepsStillBake(
                    enteredBackgroundDuringBake: watch.finish(),
                    appPhaseAfter: CameraLifecyclePolicy.Phase(UIApplication.shared.applicationState))
                out = keep ? baked : data
                if let look, CreativeLookCatalog.isSelfie(look.id) {
                    Self.trackSelfieBake(look: look, data: out, seconds: seconds,
                                         front: front, baked: out != data)
                }
            } else {
                out = data
            }
            // Stamp after bake: look/HSL re-encodes drop the original capture metadata.
            let stamped = ProTunePhotoMetadata.embedGracefully(
                into: out,
                metadata: metadata,
                preservingSource: data
            )
            lastThumb = UIImage(data: stamped)
            #if DEBUG && targetEnvironment(simulator)
            SimCamera.shared?.didFinishStill(stamped)
            #endif
            cont?.resume(returning: stamped)
        }
    }
}

extension CameraSession: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        // Runs on `videoQueue`. Storing into the strong var retains the frame
        // (Swift retains the unretained Get-rule return); the previous frame
        // is released by ARC, keeping memory flat.
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        latestProbeFrame = (buffer: pixelBuffer, timestamp: timestamp)
        // Hop to the consumer off the capture path — Vision never blocks frames.
        Task { @MainActor [weak self] in
            self?.frameConsumer?(pixelBuffer, timestamp)
            self?.refreshLivePreview(pixelBuffer)
        }
    }
}
