// Writes the newest webcam frame to <folder>/frame.jpg for every simulator on this Mac.
// Usage: webcam <folder> <camera name or ""> <minutes>
// Stops, and deletes the frame, when no run holds a lease (a file named after a live process id in
// <folder>/leases), when a Zoom meeting starts, when the screen is locked, at the time limit, or on Ctrl-C.
import AVFoundation
import CoreGraphics
import CoreImage
import Darwin
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
guard args.count == 4, let minutes = Double(args[3]) else { print("usage: webcam <folder> <camera name> <minutes>"); exit(64) }
let folder = URL(fileURLWithPath: args[1], isDirectory: true), frame = folder.appendingPathComponent("frame.jpg")

let lock = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { print("already running"); exit(0) }
func stop(_ why: String, _ code: Int32 = 0) -> Never {
    try? FileManager.default.removeItem(at: frame)
    // For runs that joined later and cannot read this output.
    try? why.write(to: folder.appendingPathComponent("stopped"), atomically: true, encoding: .utf8)
    print("stopped: \(why)")
    exit(code)
}

/// Zoom runs CptHost only while a meeting is open. Reads the process list itself, so nothing here can hang.
func inMeeting() -> Bool {
    var pids = [pid_t](repeating: 0, count: 8192)
    let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
    guard count > 0 else { return true }
    var name = [CChar](repeating: 0, count: 256)
    return pids.prefix(count).contains { proc_name($0, &name, UInt32(name.count)) > 0 && String(cString: name) == "CptHost" }
}
if inMeeting() { stop("a Zoom meeting is open", 5) }

/// macOS opens the camera for a locked Mac but sends no pictures.
func locked() -> Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }
if locked() { stop("the screen is locked, and macOS sends no webcam pictures then", 7) }

let granted = DispatchSemaphore(value: 0)
var allowed = false
AVCaptureDevice.requestAccess(for: .video) { allowed = $0; granted.signal() }
if granted.wait(timeout: .now() + 60) == .timedOut { stop("the camera permission prompt was not answered", 3) }
guard allowed else { stop("no camera permission for this terminal (System Settings, Privacy & Security, Camera)", 2) }

let cameras = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices
guard let camera = args[2].isEmpty ? cameras.first : cameras.first(where: { $0.localizedName == args[2] }) else {
    stop("no camera called \"\(args[2])\"; found: \(cameras.map(\.localizedName).joined(separator: ", "))", 4)
}

final class Writer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let context = CIContext(), sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private var last = 0.0
    private(set) var announced = false
    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard now - last > 0.09, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        last = now
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let jpeg = context.jpegRepresentation(of: CIImage(cvPixelBuffer: buffer), colorSpace: sRGB, options: [quality: 0.92]) else { return }
        try? jpeg.write(to: frame, options: .atomic)
        if !announced { announced = true; print("frames \(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))") }
    }
}

func pixels(_ f: AVCaptureDevice.Format) -> Int32 { let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription); return d.width * d.height }
let session = AVCaptureSession(), output = AVCaptureVideoDataOutput(), writer = Writer()
session.beginConfiguration()
session.addInput(try AVCaptureDeviceInput(device: camera))
if let best = camera.formats.max(by: { pixels($0) < pixels($1) }) { try camera.lockForConfiguration(); camera.activeFormat = best; camera.unlockForConfiguration() }
output.alwaysDiscardsLateVideoFrames = true
output.setSampleBufferDelegate(writer, queue: DispatchQueue(label: "frames"))
session.addOutput(output)
session.commitConfiguration()

var sources: [DispatchSourceSignal] = []
for s in [SIGINT, SIGTERM, SIGHUP] {
    signal(s, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: s, queue: .main)
    source.setEventHandler { stop("signal") }
    source.resume()
    sources.append(source)
}
var problem = "none"
let failed = NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) {
    problem = ($0.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription ?? "unknown"
}
let opened = Date(), limit = opened.addingTimeInterval(minutes * 60)
let watch = DispatchSource.makeTimerSource(queue: .main)
watch.schedule(deadline: .now() + 2, repeating: 1)
watch.setEventHandler {
    if Date() > limit { stop("time limit of \(args[3]) minutes") }
    if inMeeting() { stop("a Zoom meeting started", 5) }
    if locked() { stop("the screen was locked", 7) }
    if !writer.announced, Date().timeIntervalSince(opened) > 15 {
        stop("\(camera.localizedName) opened but sent no picture (suspended: \(camera.isSuspended), used by another app: \(camera.isInUseByAnotherApplication), error: \(problem))", 6)
    }
    let leases = (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("leases").path)) ?? []
    if !leases.contains(where: { Int32($0).map { kill($0, 0) == 0 } ?? false }) { stop("no run is using it") }
}
watch.resume()
// Off the main queue: opening a camera can block, and the watch above must still be able to stop it.
DispatchQueue.global().async { session.startRunning() }
dispatchMain()
