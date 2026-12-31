#if DEBUG && targetEnvironment(simulator)
import AVFoundation

/// `AVCaptureDevice`, `AVCaptureDeviceInput` and friends have no usable initialiser, so instances are
/// allocated directly and never freed. Stored properties therefore start as zeroed memory: keep them optional.
func simInstance<T: NSObject>(_ type: T.Type) -> T {
    let object = unsafeDowncast(class_createInstance(type, 0) as AnyObject, to: type)
    _ = Unmanaged.passRetained(object)
    return object
}

/// An out-of-range write stops the app on a phone, so it stops it here too.
private func require(_ ok: Bool, _ what: String) {
    if !ok { NSException(name: .rangeException, reason: "Simulated camera: \(what) is outside the device's range", userInfo: nil).raise() }
}

/// Everything about one lens that the app can write, behind one lock (written on the main and camera queues).
final class SimDeviceState {
    struct Values {
        var sensor: SimSensor
        var format = 0
        var zoom = 1.0
        var focusMode = AVCaptureDevice.FocusMode.continuousAutoFocus
        var focusPoint = CGPoint(x: 0.5, y: 0.5)
        var exposurePoint = CGPoint(x: 0.5, y: 0.5)
        var lensPosition: Float = 0.5
        var torch = AVCaptureDevice.TorchMode.off
        var minFrame = CMTime(value: 1, timescale: 30)
        var maxFrame = CMTime(value: 1, timescale: 30)
        var subjectMonitoring = false
    }
    private let lock = NSLock()
    private var values: Values
    init(lens: SimLens, scene: SimScene) { values = Values(sensor: SimSensor(lens: lens, scene: scene)) }
    func read<T>(_ body: (Values) -> T) -> T { lock.withLock { body(values) } }
    func write(_ body: (inout Values) -> Void) { lock.withLock { body(&values) } }
}

private final class SimFrameRateRange: AVFrameRateRange {
    var fps: NSNumber?
    override var minFrameRate: Double { 1 }
    override var maxFrameRate: Double { fps?.doubleValue ?? 30 }
    override var minFrameDuration: CMTime { CMTime(value: 1, timescale: CMTimeScale(maxFrameRate)) }
    override var maxFrameDuration: CMTime { CMTime(value: 1, timescale: 1) }
}

final class SimFormat: AVCaptureDevice.Format {
    fileprivate var lens: Box<SimLens>?
    fileprivate var ranges: [AVFrameRateRange]?
    fileprivate var video: CMVideoFormatDescription?
    override var formatDescription: CMFormatDescription { video! }
    override var videoSupportedFrameRateRanges: [AVFrameRateRange] { ranges ?? [] }
    override var minISO: Float { lens!.value.isoRange.lowerBound }
    override var maxISO: Float { lens!.value.isoRange.upperBound }
    override var minExposureDuration: CMTime { CMTime(seconds: lens!.value.shutterRange.lowerBound, preferredTimescale: 1_000_000) }
    override var maxExposureDuration: CMTime { CMTime(seconds: lens!.value.shutterRange.upperBound, preferredTimescale: 1_000_000) }
    override var videoFieldOfView: Float { lens!.value.fieldOfView }
    override var isVideoHDRSupported: Bool { false }
}

fileprivate final class Box<T> { let value: T; init(_ value: T) { self.value = value } }

/// A camera the app's own code can drive. Only device behaviour lives here; clamping, notes, ordering and
/// recipes stay in the app.
final class SimCaptureDevice: AVCaptureDevice {
    private var box: SimDeviceState?
    private var lensBox: Box<SimLens>?
    private var allFormats: [SimFormat]?
    private(set) var input: SimDeviceInput?
    var state: SimDeviceState { box! }
    var lens: SimLens { lensBox!.value }
    private var now: Double { CACurrentMediaTime() }

    static func make(_ lens: SimLens, scene: SimScene) -> SimCaptureDevice {
        let device = simInstance(SimCaptureDevice.self)
        device.box = SimDeviceState(lens: lens, scene: scene)
        device.lensBox = Box(lens)
        // Photo, 1080p60 and 4K60: enough for the app's format hints.
        device.allFormats = [(4032, 3024, 30.0), (1920, 1080, 60), (3840, 2160, 60)].map { width, height, fps in
            let format = simInstance(SimFormat.self), range = simInstance(SimFrameRateRange.self)
            range.fps = NSNumber(value: fps)
            format.lens = Box(lens)
            format.ranges = [range]
            var video: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCVPixelFormatType_32BGRA, width: Int32(width), height: Int32(height), extensions: nil, formatDescriptionOut: &video)
            format.video = video
            return format
        }
        let input = simInstance(SimDeviceInput.self)
        input.simDevice = device
        device.input = input
        return device
    }

    /// Changing the format or preset drops zoom and custom exposure, as `CameraSession+Video` expects.
    func selectFormat(_ index: Int) {
        state.write { $0.format = index; $0.zoom = 1; $0.sensor.setAuto(self.now); $0.minFrame = CMTime(value: 1, timescale: 30); $0.maxFrame = CMTime(value: 1, timescale: 30) }
    }

    override var uniqueID: String { "sim.\(lens.position == .front ? "front" : "back").\(lens.type.rawValue)" }
    override var localizedName: String { "Simulated camera" }
    override var deviceType: AVCaptureDevice.DeviceType { lens.type }
    override var position: AVCaptureDevice.Position { lens.position }
    override var isConnected: Bool { true }
    override func hasMediaType(_ mediaType: AVMediaType) -> Bool { mediaType == .video }
    override func lockForConfiguration() throws {}
    override func unlockForConfiguration() {}
    override var formats: [AVCaptureDevice.Format] { allFormats ?? [] }
    override var activeFormat: AVCaptureDevice.Format {
        get { allFormats![state.read { $0.format }] }
        set { if let i = allFormats?.firstIndex(where: { $0 === newValue }) { selectFormat(i) } }
    }
    override var activeVideoMinFrameDuration: CMTime {
        get { state.read { $0.minFrame } }
        set { state.write { $0.minFrame = newValue.isValid ? newValue : CMTime(value: 1, timescale: 30) } }
    }
    override var activeVideoMaxFrameDuration: CMTime {
        get { state.read { $0.maxFrame } }
        set { state.write { $0.maxFrame = newValue.isValid ? newValue : CMTime(value: 1, timescale: 30) } }
    }
    override var isSubjectAreaChangeMonitoringEnabled: Bool {
        get { state.read { $0.subjectMonitoring } }
        set { state.write { $0.subjectMonitoring = newValue } }
    }

    // MARK: Exposure

    override func isExposureModeSupported(_ mode: AVCaptureDevice.ExposureMode) -> Bool { true }
    override var exposureMode: AVCaptureDevice.ExposureMode {
        get { state.read { switch $0.sensor.mode { case .auto: return .continuousAutoExposure; case .locked: return .locked; case .custom: return .custom } } }
        set {
            state.write {
                switch newValue {
                case .locked: $0.sensor.setLocked(self.now)
                case .custom: let e = $0.sensor.exposure(self.now); $0.sensor.setCustom(shutter: e.shutter, iso: e.iso)
                default: $0.sensor.setAuto(self.now)
                }
            }
        }
    }
    override var exposureDuration: CMTime { CMTime(seconds: state.read { $0.sensor.exposure(self.now).shutter }, preferredTimescale: 1_000_000_000) }
    override var iso: Float { state.read { $0.sensor.exposure(self.now).iso } }
    override var lensAperture: Float { Float(lens.aperture) }
    override var isAdjustingExposure: Bool { state.read { $0.sensor.isAdjusting(self.now) } }
    override var exposureTargetOffset: Float { state.read { $0.sensor.targetOffset(self.now) } }
    override var exposureTargetBias: Float { state.read { $0.sensor.bias } }
    override var minExposureTargetBias: Float { -8 }
    override var maxExposureTargetBias: Float { 8 }
    override var isExposurePointOfInterestSupported: Bool { true }
    override var exposurePointOfInterest: CGPoint { get { state.read { $0.exposurePoint } } set { state.write { $0.exposurePoint = newValue } } }

    override func setExposureModeCustom(duration: CMTime, iso: Float, completionHandler handler: ((CMTime) -> Void)?) {
        let current = state.read { $0.sensor.exposure(self.now) }
        let shutter = duration == AVCaptureDevice.currentExposureDuration ? current.shutter : duration.seconds
        let isoValue = iso == AVCaptureDevice.currentISO ? current.iso : iso
        require(shutter >= lens.shutterRange.lowerBound - 1e-6 && shutter <= lens.shutterRange.upperBound + 1e-6, "shutter \(shutter) s")
        require(lens.isoRange.contains(isoValue), "ISO \(isoValue)")
        state.write { $0.sensor.setCustom(shutter: shutter, iso: isoValue) }
        finish(handler)
    }
    override func setExposureTargetBias(_ bias: Float, completionHandler handler: ((CMTime) -> Void)?) {
        require((minExposureTargetBias...maxExposureTargetBias).contains(bias), "exposure bias \(bias)")
        state.write { $0.sensor.setBias(bias, self.now) }
        finish(handler)
    }
    /// Phones call back once the first frame with the new values has been captured.
    private func finish(_ handler: ((CMTime) -> Void)?) {
        guard let handler else { return }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.07) { handler(CMClockGetTime(CMClockGetHostTimeClock())) }
    }

    // MARK: White balance

    override func isWhiteBalanceModeSupported(_ mode: AVCaptureDevice.WhiteBalanceMode) -> Bool { true }
    override var isLockingWhiteBalanceWithCustomDeviceGainsSupported: Bool { true }
    override var whiteBalanceMode: AVCaptureDevice.WhiteBalanceMode {
        get { state.read { $0.sensor.lockedGains == nil ? .continuousAutoWhiteBalance : .locked } }
        set { state.write { if newValue == .locked { $0.sensor.lockWhiteBalance() } else { $0.sensor.autoWhiteBalance() } } }
    }
    override var isAdjustingWhiteBalance: Bool { false }
    override var maxWhiteBalanceGain: Float { SimSensor.maxGain }
    override var deviceWhiteBalanceGains: AVCaptureDevice.WhiteBalanceGains { state.read { $0.sensor.gains } }
    override func deviceWhiteBalanceGains(for values: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues) -> AVCaptureDevice.WhiteBalanceGains {
        SimSensor.gains(kelvin: Double(values.temperature), tint: Double(values.tint))
    }
    override func temperatureAndTintValues(for gains: AVCaptureDevice.WhiteBalanceGains) -> AVCaptureDevice.WhiteBalanceTemperatureAndTintValues {
        let v = SimSensor.temperatureAndTint(gains)
        return .init(temperature: Float(v.kelvin), tint: Float(v.tint))
    }
    override func setWhiteBalanceModeLocked(with gains: AVCaptureDevice.WhiteBalanceGains, completionHandler handler: ((CMTime) -> Void)?) {
        for g in [gains.redGain, gains.greenGain, gains.blueGain] { require(g >= 1 && g <= maxWhiteBalanceGain, "white balance gain \(g)") }
        state.write { $0.sensor.lockWhiteBalance(gains) }
        finish(handler)
    }

    // MARK: Focus, zoom, light (recorded; only zoom changes the picture)

    override func isFocusModeSupported(_ mode: AVCaptureDevice.FocusMode) -> Bool { mode == .locked || lens.hasAutofocus }
    override var minimumFocusDistance: Int { lens.minimumFocusMM }
    override var focusMode: AVCaptureDevice.FocusMode { get { state.read { $0.focusMode } } set { state.write { $0.focusMode = newValue } } }
    override var isFocusPointOfInterestSupported: Bool { lens.hasAutofocus }
    override var focusPointOfInterest: CGPoint { get { state.read { $0.focusPoint } } set { state.write { $0.focusPoint = newValue } } }
    override var isLockingFocusWithCustomLensPositionSupported: Bool { lens.hasAutofocus }
    override var lensPosition: Float { state.read { $0.lensPosition } }
    override func setFocusModeLocked(lensPosition: Float, completionHandler handler: ((CMTime) -> Void)?) {
        state.write { $0.focusMode = .locked; $0.lensPosition = lensPosition }
        finish(handler)
    }
    override var minAvailableVideoZoomFactor: CGFloat { 1 }
    override var maxAvailableVideoZoomFactor: CGFloat { lens.maxZoom }
    override var videoZoomFactor: CGFloat {
        get { state.read { $0.zoom } }
        set { require(newValue >= 1 && newValue <= lens.maxZoom, "zoom \(newValue)"); state.write { $0.zoom = newValue } }
    }
    override var isRampingVideoZoom: Bool { false }
    override var hasTorch: Bool { lens.position == .back }
    override var isTorchAvailable: Bool { hasTorch }
    override func isTorchModeSupported(_ mode: AVCaptureDevice.TorchMode) -> Bool { hasTorch }
    override var torchMode: AVCaptureDevice.TorchMode { get { state.read { $0.torch } } set { state.write { $0.torch = newValue } } }
    override func setTorchModeOn(level: Float) throws { state.write { $0.torch = .on } }
    override var isLowLightBoostSupported: Bool { false }
}

final class SimDeviceInput: AVCaptureDeviceInput {
    fileprivate var simDevice: SimCaptureDevice?
    override var device: AVCaptureDevice { simDevice! }
    override var ports: [AVCaptureInput.Port] { [] }
}

final class SimDiscoverySession: AVCaptureDevice.DiscoverySession {
    fileprivate var found: [AVCaptureDevice]?
    override var devices: [AVCaptureDevice] { found ?? [] }
    static func make(_ devices: [AVCaptureDevice]) -> SimDiscoverySession {
        let session = simInstance(SimDiscoverySession.self)
        session.found = devices
        return session
    }
}
#endif
