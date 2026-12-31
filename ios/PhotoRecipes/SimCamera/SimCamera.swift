#if DEBUG && targetEnvironment(simulator)
import AVFoundation
import SwiftUI
import VideoToolbox

/// Simulator-only camera for UI tests. Does nothing unless the app is launched with `SIM_CAMERA=1`, and is
/// not compiled for devices or Release. The app's own camera code runs on top of it unchanged.
/// How to use it, and what it does not prove: `scripts/sim-camera/README.md`.
///
/// Launch environment: `SIM_CAMERA` (1), `SIM_OFFLINE` (1), `SIM_CAMERA_DIR` (state, stills, control file),
/// `SIM_CAMERA_IMAGE` (picture path, or `chart`), `SIM_CAMERA_SCENE` (a preset or an EV number),
/// `SIM_CAMERA_PROFILE` (`pro`, `standard`, `16e`), `SIM_KEEP_DATA` (1 keeps the app's saved settings).
final class SimCamera {
    private(set) static var shared: SimCamera?

    let folder: URL
    let source: SimFrameSource
    let devices: [SimCaptureDevice]
    let profile: String
    weak var activeSession: SimCaptureSession?
    private weak var finder: CALayer?
    private weak var router: CameraRouter?
    private weak var optimizer: AutoOptimizeController?
    private let state: SimStateFile
    private var lastCommand = 0
    private var handling = false

    /// Call first thing at launch, before anything can touch the network or the camera.
    static func startIfRequested(_ env: [String: String] = ProcessInfo.processInfo.environment) {
        if env["SIM_OFFLINE"] == "1" { SimNetworkBlock.install() }
        guard shared == nil, env["SIM_CAMERA"] == "1" else { return }
        // Every launch starts like a new install, so quotas and first-run cards do not depend on earlier tests.
        if env["SIM_KEEP_DATA"] != "1", let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        shared = SimCamera(env)
        shared?.takeOverDiscovery()
    }

    private init(_ env: [String: String]) {
        folder = URL(fileURLWithPath: env["SIM_CAMERA_DIR"] ?? NSTemporaryDirectory() + "sim-camera", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        source = SimFrameSource(path: Self.path(env["SIM_CAMERA_IMAGE"]))
        let profile = env["SIM_CAMERA_PROFILE"].flatMap { SimLens.profiles[$0] == nil ? nil : $0 } ?? "pro"
        let scene = env["SIM_CAMERA_SCENE"].flatMap(Self.scene) ?? SimScene.named("daylight")!
        self.profile = profile
        devices = SimLens.profiles[profile]!.map { SimCaptureDevice.make($0, scene: scene) }
        state = SimStateFile(folder: folder)
    }

    private static func path(_ value: String?) -> String? { value == nil || value == "chart" ? nil : value }
    private static func scene(_ value: String) -> SimScene? {
        SimScene.named(value) ?? Double(value).map { SimScene(name: "EV \($0)", ev100: $0, kelvin: 5600) }
    }

    /// Discovery, the default device of a type, and input creation return simulated lenses, wherever the app asks for them.
    private func takeOverDiscovery() {
        typealias DiscoverOriginal = @convention(c) (AnyObject, Selector, NSArray, NSString?, Int) -> AVCaptureDevice.DiscoverySession
        typealias Discover = @convention(block) (AnyObject, NSArray, NSString?, Int) -> AVCaptureDevice.DiscoverySession
        simReplace(object_getClass(AVCaptureDevice.DiscoverySession.self)!, NSSelectorFromString("discoverySessionWithDeviceTypes:mediaType:position:")) { [devices] original in
            { target, types, media, position in
                if Self.calledByAVFoundation() {
                    return unsafeBitCast(original.imp, to: DiscoverOriginal.self)(target, original.selector, types, media, position)
                }
                let wanted = types.compactMap { $0 as? String }
                return SimDiscoverySession.make(wanted.flatMap { type in
                    devices.filter { $0.deviceType.rawValue == type && (position == 0 || $0.position.rawValue == position) }
                })
            } as Discover
        }
        typealias DefaultOriginal = @convention(c) (AnyObject, Selector, NSString, NSString?, Int) -> AVCaptureDevice?
        typealias Default = @convention(block) (AnyObject, NSString, NSString?, Int) -> AVCaptureDevice?
        simReplace(object_getClass(AVCaptureDevice.self)!, NSSelectorFromString("defaultDeviceWithDeviceType:mediaType:position:")) { [devices] original in
            { target, type, media, position in
                if Self.calledByAVFoundation() {
                    return unsafeBitCast(original.imp, to: DefaultOriginal.self)(target, original.selector, type, media, position)
                }
                return devices.first { $0.deviceType.rawValue == type as String && (position == 0 || $0.position.rawValue == position) }
            } as Default
        }
        typealias Original = @convention(c) (AnyObject, Selector, AVCaptureDevice, UnsafeMutableRawPointer?) -> AnyObject?
        typealias Make = @convention(block) (AnyObject, AVCaptureDevice, UnsafeMutableRawPointer?) -> AnyObject?
        simReplace(AVCaptureDeviceInput.self, NSSelectorFromString("initWithDevice:error:")) { original in
            { target, device, error in
                guard let input = (device as? SimCaptureDevice)?.input else {
                    return unsafeBitCast(original.imp, to: Original.self)(target, original.selector, device, error)
                }
                // Callers of an initialiser own what it returns; a block returns unowned.
                return Unmanaged.passRetained(input).takeUnretainedValue()
            } as Make
        }
    }

    /// AVFoundation looks up cameras itself, for example to build photo settings, and reads private storage that
    /// simulated lenses do not have.
    private static func calledByAVFoundation() -> Bool {
        Thread.callStackReturnAddresses.prefix(10).contains { address in
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: address.uintValue), &info) != 0, let file = info.dli_fname else { return false }
            return String(cString: file).contains("/AVFCapture.framework/")
        }
    }

    // MARK: Hooks called by the app

    static func makeSession() -> AVCaptureSession { shared == nil ? AVCaptureSession() : SimCaptureSession() }

    /// The real preview layer has nothing to show in a simulator, so the raw finder is drawn under everything else in it.
    func attachFinder(to layer: CALayer) {
        let raw = CALayer()
        raw.name = "simCamera.finder"
        raw.contentsGravity = .resizeAspectFill
        raw.masksToBounds = true
        raw.zPosition = -1
        layer.insertSublayer(raw, at: 0)
        finder = raw
    }

    @MainActor func attach(router: CameraRouter, optimizer: AutoOptimizeController) {
        self.router = router
        self.optimizer = optimizer
    }

    /// The finished JPEG, exactly as the app hands it to Photos.
    @MainActor func didFinishStill(_ jpeg: Data) { state.saveStill(jpeg) }

    // MARK: Per frame

    func didProduceFrame(_ buffer: CVPixelBuffer, session: SimCaptureSession) {
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        let mean = SimStateFile.mean(CIImage(cvPixelBuffer: buffer), source.context)
        // Waiting keeps frames from piling up when the main thread is busy.
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                if let finder, let superlayer = finder.superlayer {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    finder.frame = superlayer.bounds
                    finder.contents = image
                    CATransaction.commit()
                }
                guard let camera = session.videoOutput?.sampleBufferDelegate as? CameraSession else { return }
                state.update(camera: camera, optimizer: optimizer, device: session.device, profile: profile, finderMean: mean, commandsDone: handling ? lastCommand - 1 : lastCommand, context: source.context)
                readControl(camera)
            }
        }
    }

    // MARK: Control file

    /// `control.json` from the test. Camera values go through the same `CameraSession` calls the dials use.
    private struct Command: Decodable {
        var id: Int
        var scene, image, applyRecipe, whiteBalance, lens, leakCheck: String?
        var ev100, kelvin, shutter, zoom: Double?
        var iso, ev: Float?
        var reset: Bool?
    }

    @MainActor private func readControl(_ camera: CameraSession) {
        guard !handling, let data = try? Data(contentsOf: folder.appendingPathComponent("control.json")),
              let command = try? JSONDecoder().decode(Command.self, from: data), command.id > lastCommand else { return }
        handling = true
        lastCommand = command.id
        Task { @MainActor in
            await run(command, camera)
            handling = false
        }
    }

    @MainActor private func run(_ c: Command, _ camera: CameraSession) async {
        if let image = c.image { source.use(path: Self.path(image)) }
        if c.scene != nil || c.ev100 != nil || c.kelvin != nil {
            var scene = c.scene.flatMap(Self.scene) ?? devices[0].state.read { $0.sensor.scene }
            if let v = c.ev100 { scene.ev100 = v; scene.name = "EV \(v)" }
            if let v = c.kelvin { scene.kelvin = v }
            for d in devices { d.state.write { $0.sensor.setScene(scene, CACurrentMediaTime()) } }
        }
        if c.reset == true { camera.resetToDefaults(reason: "sim_camera") }
        if let v = c.lens.flatMap(CameraSession.LensChoice.init(rawValue:)) { camera.selectLens(v) }
        if let v = c.shutter { await camera.setShutter(v) }
        if let v = c.iso { await camera.setISO(v) }
        if let v = c.ev { camera.setEV(v) }
        if let v = c.whiteBalance { camera.applyWhiteBalance(.mode(v)) }
        if let v = c.zoom { camera.setZoomFactor(v) }
        if let id = c.applyRecipe {
            if let recipe = BundledPresets.recipe(id: id), let router { router.openCamera(staging: recipe, apply: true) } else { state.problem = "No recipe with id \(id)" }
        }
        if let url = c.leakCheck.flatMap(URL.init(string:)) { state.networkLeaks = await SimNetworkBlock.leaks(to: url) }
    }
}
#endif
