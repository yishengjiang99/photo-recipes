#if DEBUG && targetEnvironment(simulator)
import AVFoundation
import CoreImage
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Session that holds the app's inputs and outputs and feeds them from `SimCameraFeed`. It never opens the
/// Mac's camera or microphone.
final class SimCaptureSession: AVCaptureSession {
    private let lock = NSRecursiveLock()
    private var heldInputs: [AVCaptureInput] = []
    private var heldOutputs: [AVCaptureOutput] = []
    private var started = false
    private var preset = AVCaptureSession.Preset.high
    private lazy var feed = SimCameraFeed(session: self)

    var device: SimCaptureDevice? { lock.withLock { heldInputs.lazy.compactMap { ($0 as? SimDeviceInput)?.device as? SimCaptureDevice }.first } }
    var videoOutput: AVCaptureVideoDataOutput? { lock.withLock { heldOutputs.lazy.compactMap { $0 as? AVCaptureVideoDataOutput }.first } }

    override var inputs: [AVCaptureInput] { lock.withLock { heldInputs } }
    override var outputs: [AVCaptureOutput] { lock.withLock { heldOutputs } }
    override var connections: [AVCaptureConnection] { [] }
    override func beginConfiguration() {}
    override func commitConfiguration() {}
    override func canSetSessionPreset(_ preset: AVCaptureSession.Preset) -> Bool { true }
    override var sessionPreset: AVCaptureSession.Preset {
        get { lock.withLock { preset } }
        set {
            let changed = lock.withLock { let c = preset != newValue; preset = newValue; return c }
            if changed, newValue != .inputPriority { device?.selectFormat(newValue == .photo ? 0 : 1) }
        }
    }
    override func canAddInput(_ input: AVCaptureInput) -> Bool { true }
    override func addInput(_ input: AVCaptureInput) { lock.withLock { heldInputs.append(input) } }
    override func removeInput(_ input: AVCaptureInput) { lock.withLock { heldInputs.removeAll { $0 === input } } }
    override func canAddOutput(_ output: AVCaptureOutput) -> Bool { true }
    override func addOutput(_ output: AVCaptureOutput) {
        // Safe because SimPhotoOutput adds no storage.
        if type(of: output) == AVCapturePhotoOutput.self { object_setClass(output, SimPhotoOutput.self) }
        lock.withLock { heldOutputs.append(output) }
    }
    override func removeOutput(_ output: AVCaptureOutput) { lock.withLock { heldOutputs.removeAll { $0 === output } } }
    override var isRunning: Bool { lock.withLock { started } }
    override func startRunning() {
        lock.withLock { started = true }
        SimCamera.shared?.activeSession = self
        feed.start()
    }
    override func stopRunning() {
        lock.withLock { started = false }
        feed.stop()
    }
}

/// Stands in for the still output; `CameraSession`'s own delegate then bakes and stamps the picture.
final class SimPhotoOutput: AVCapturePhotoOutput {
    private static let connection = simInstance(AVCaptureConnection.self)
    private static var dimensions = CMVideoDimensions(width: 4032, height: 3024)
    override var connections: [AVCaptureConnection] { [Self.connection] }
    override func connection(with mediaType: AVMediaType) -> AVCaptureConnection? { nil }
    override var maxPhotoDimensions: CMVideoDimensions { get { Self.dimensions } set { Self.dimensions = newValue } }

    override func capturePhoto(with settings: AVCapturePhotoSettings, delegate: AVCapturePhotoCaptureDelegate) {
        guard let device = SimCamera.shared?.activeSession?.device else { return }
        let frames: [SimSensor] = {
            let sensor = device.state.read { $0.sensor }
            guard let bracket = settings as? AVCapturePhotoBracketSettings else { return [sensor] }
            return bracket.bracketedSettings.compactMap { $0 as? AVCaptureManualExposureBracketedStillImageSettings }.map {
                var s = sensor
                s.setCustom(shutter: $0.exposureDuration.seconds, iso: $0.iso)
                return s
            }
        }()
        let zoom = device.state.read { $0.zoom }
        DispatchQueue.global(qos: .userInitiated).async {
            for sensor in frames {
                Thread.sleep(forTimeInterval: sensor.exposure(CACurrentMediaTime()).shutter)
                let photo = simInstance(SimPhoto.self)
                photo.jpeg = SimCamera.shared?.source.still(sensor: sensor, zoom: zoom)
                delegate.photoOutput?(self, didFinishProcessingPhoto: photo, error: nil)
            }
            delegate.photoOutput?(self, didFinishCaptureFor: simInstance(AVCaptureResolvedPhotoSettings.self), error: nil)
        }
    }
}

private final class SimPhoto: AVCapturePhoto {
    var jpeg: Data?
    override func fileDataRepresentation() -> Data? { defer { jpeg = nil }; return jpeg }
}

/// Finder frames at a fixed rate, delivered like the phone does: a sample buffer to the video output's own
/// delegate, on the delegate's queue.
final class SimCameraFeed {
    static let fps = 10.0
    private static let size = CGSize(width: 1080, height: 1440)
    private let queue = DispatchQueue(label: "sim-camera.feed", qos: .userInitiated)
    private let connection = simInstance(AVCaptureConnection.self)
    private weak var session: SimCaptureSession?
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?

    init(session: SimCaptureSession) { self.session = session }

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 1 / Self.fps)
            t.setEventHandler { [weak self] in autoreleasepool { self?.tick() } }
            t.resume()
            timer = t
        }
    }

    func stop() { queue.async { [self] in timer?.cancel(); timer = nil } }

    private func tick() {
        guard let session, session.isRunning, let sim = SimCamera.shared, let device = session.device else { return }
        let state = device.state.read { $0 }
        guard let buffer = makeBuffer() else { return }
        sim.source.render(into: buffer, size: Self.size, sensor: state.sensor, zoom: state.zoom, mirrored: device.position == .front)
        guard let sample = sampleBuffer(buffer) else { return }
        if let output = session.videoOutput, let delegate = output.sampleBufferDelegate, let queue = output.sampleBufferCallbackQueue {
            queue.sync { delegate.captureOutput?(output, didOutput: sample, from: connection) }
        }
        sim.didProduceFrame(buffer, session: session)
    }

    private func makeBuffer() -> CVPixelBuffer? {
        if pool == nil {
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: Int(Self.size.width), kCVPixelBufferHeightKey: Int(Self.size.height),
                kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true,
            ] as CFDictionary, &pool)
        }
        var buffer: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
        return buffer
    }

    private func sampleBuffer(_ buffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(Self.fps)), presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }
}

/// The picture in front of the camera: a file (re-read when it changes, so a live feed works) or a chart.
final class SimFrameSource {
    let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, .cacheIntermediates: false])
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private let lock = NSLock()
    private var path: String?
    private var loaded: (modified: Date, image: CIImage)?
    private lazy var chart = Self.makeChart()
    private let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 900, height: 1200))

    init(path: String?) { self.path = path }
    func use(path: String?) { lock.withLock { self.path = path; loaded = nil } }

    /// Upright 3:4 picture. An unreadable file keeps the previous one, or is black: never the chart, which would
    /// pass for a real picture.
    private func picture() -> CIImage {
        lock.withLock {
            guard let path else { return chart }
            let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date ?? .distantPast
            if let loaded, loaded.modified == modified { return loaded.image }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let raw = CIImage(data: data, options: [.applyOrientationProperty: true]),
                  let cg = context.createCGImage(Self.crop(raw), from: Self.crop(raw).extent, format: .RGBA8, colorSpace: sRGB) else { return loaded?.image ?? black }
            let image = CIImage(cgImage: cg)
            loaded = (modified, image)
            return image
        }
    }

    private static func crop(_ image: CIImage) -> CIImage {
        let e = image.extent, w = min(e.width, e.height * 0.75).rounded(.down), h = (w / 0.75).rounded(.down)
        let r = CGRect(x: e.midX - w / 2, y: e.midY - h / 2, width: w, height: h).integral.intersection(e)
        return image.cropped(to: r).transformed(by: .init(translationX: -r.minX, y: -r.minY))
    }

    private func developed(_ sensor: SimSensor, zoom: Double) -> CIImage {
        var image = picture()
        if zoom > 1 {
            let e = image.extent, margin = (1 - 1 / zoom) / 2
            let r = e.insetBy(dx: e.width * margin, dy: e.height * margin)
            let toOrigin = CGAffineTransform(translationX: -r.minX, y: -r.minY)
            image = image.cropped(to: r).transformed(by: toOrigin.concatenating(CGAffineTransform(scaleX: zoom, y: zoom)))
        }
        return sensor.expose(image, CACurrentMediaTime())
    }

    func render(into buffer: CVPixelBuffer, size: CGSize, sensor: SimSensor, zoom: Double, mirrored: Bool) {
        var image = developed(sensor, zoom: zoom)
        image = image.transformed(by: .init(scaleX: size.width / image.extent.width, y: size.height / image.extent.height))
        if mirrored { image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -size.width, y: 0)) }
        context.render(image, to: buffer, bounds: CGRect(origin: .zero, size: size), colorSpace: sRGB)
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, sRGB, .shouldPropagate)
    }

    func still(sensor: SimSensor, zoom: Double) -> Data? {
        let image = developed(sensor, zoom: zoom)
        guard let cg = context.createCGImage(image, from: image.extent.integral, format: .RGBA8, colorSpace: sRGB) else { return nil }
        let e = sensor.exposure(CACurrentMediaTime()), out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifExposureTime: e.shutter, kCGImagePropertyExifISOSpeedRatings: [Int(e.iso.rounded())],
                kCGImagePropertyExifFNumber: sensor.lens.aperture, kCGImagePropertyExifExposureBiasValue: sensor.bias,
            ],
        ] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Grey steps over saturated patches: flat, known colours with no noise.
    private static func makeChart() -> CIImage {
        let size = CGSize(width: 1080, height: 1440)
        let image = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.preferredRange = .standard; return f }()).image { c in
            let patches: [[UIColor]] = [
                [0.1, 0.3, 0.5, 0.7].map { UIColor(white: $0, alpha: 1) },
                [.init(red: 0.6, green: 0.2, blue: 0.2, alpha: 1), .init(red: 0.2, green: 0.5, blue: 0.25, alpha: 1), .init(red: 0.2, green: 0.3, blue: 0.6, alpha: 1), .init(red: 0.65, green: 0.55, blue: 0.2, alpha: 1)],
                [.init(red: 0.76, green: 0.58, blue: 0.5, alpha: 1), .init(red: 0.4, green: 0.27, blue: 0.2, alpha: 1), .init(white: 0.46, alpha: 1), .init(red: 0.35, green: 0.5, blue: 0.62, alpha: 1)],
            ]
            for (y, row) in patches.enumerated() {
                for (x, color) in row.enumerated() {
                    color.setFill()
                    c.fill(CGRect(x: size.width / 4 * CGFloat(x), y: size.height / 3 * CGFloat(y), width: size.width / 4, height: size.height / 3))
                }
            }
        }
        return CIImage(cgImage: image.cgImage!)
    }
}
#endif
