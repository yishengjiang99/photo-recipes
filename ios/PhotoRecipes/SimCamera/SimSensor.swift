#if DEBUG && targetEnvironment(simulator)
import AVFoundation
import CoreImage

/// Light in front of the simulated camera. The source picture counts as correctly exposed and
/// neutral in this light, so any difference on screen comes from the camera's own settings.
struct SimScene: Equatable {
    var name: String
    /// Exposure value at ISO 100. +1 is one stop more light.
    var ev100: Double
    var kelvin: Double

    static let presets = [
        SimScene(name: "daylight", ev100: 14, kelvin: 5600),
        SimScene(name: "overcast", ev100: 12, kelvin: 6500),
        SimScene(name: "indoor", ev100: 7, kelvin: 4000),
        SimScene(name: "lamp", ev100: 5, kelvin: 2700),
        SimScene(name: "candle", ev100: 2, kelvin: 2000),
    ]
    static func named(_ name: String) -> SimScene? { presets.first { $0.name == name } }
}

/// Limits of one simulated lens. Representative round numbers, not measured from a phone.
struct SimLens {
    var type: AVCaptureDevice.DeviceType
    var position: AVCaptureDevice.Position
    var aperture: Double
    var isoRange: ClosedRange<Float>
    var shutterRange: ClosedRange<Double> = (1.0 / 20_000)...1
    var maxZoom: Double = 10
    var fieldOfView: Float
    /// Closest distance the lens focuses on. A lens without autofocus stays sharp only further away.
    var minimumFocusMM: Int
    var hasAutofocus = true

    static let ultraWide = SimLens(type: .builtInUltraWideCamera, position: .back, aperture: 2.2, isoRange: 50...3200, fieldOfView: 106, minimumFocusMM: 20)
    static let fixedUltraWide = SimLens(type: .builtInUltraWideCamera, position: .back, aperture: 2.4, isoRange: 50...3200, fieldOfView: 106, minimumFocusMM: 300, hasAutofocus: false)
    static let wide = SimLens(type: .builtInWideAngleCamera, position: .back, aperture: 1.78, isoRange: 50...6400, fieldOfView: 73, minimumFocusMM: 200)
    static let tele = SimLens(type: .builtInTelephotoCamera, position: .back, aperture: 2.8, isoRange: 50...3200, fieldOfView: 20, minimumFocusMM: 1000)
    static let front = SimLens(type: .builtInWideAngleCamera, position: .front, aperture: 1.9, isoRange: 50...3200, maxZoom: 5, fieldOfView: 70, minimumFocusMM: 200)

    /// Phone models by the lenses they have.
    static let profiles: [String: [SimLens]] = [
        "pro": [.ultraWide, .wide, .tele, .front],
        "standard": [.fixedUltraWide, .wide, .front],
        "16e": [.wide, .front],
    ]
}

/// Exposure and white balance state of one lens, and what that does to a picture.
struct SimSensor {
    enum Mode { case auto, locked, custom }
    static let settleSeconds = 0.35
    static let maxGain: Float = 4

    let lens: SimLens
    var scene: SimScene
    private(set) var mode = Mode.auto
    private(set) var bias: Float = 0
    private var held: (shutter: Double, iso: Float) = (1 / 60, 100)
    /// Auto exposure moves from here to its target over `settleSeconds`.
    private var rampFrom: (time: Double, stops: Double) = (-10, 0)
    /// Nil while white balance is automatic.
    private(set) var lockedGains: AVCaptureDevice.WhiteBalanceGains?

    init(lens: SimLens, scene: SimScene) { self.lens = lens; self.scene = scene }

    // MARK: Exposure

    /// shutter × ISO that exposes the scene correctly: N² × 100 / 2^EV.
    private var correctProduct: Double { lens.aperture * lens.aperture * 100 / pow(2, scene.ev100) }

    private func ramp(_ now: Double) -> Double { min(max((now - rampFrom.time) / Self.settleSeconds, 0), 1) }

    func isAdjusting(_ now: Double) -> Bool { mode == .auto && ramp(now) < 1 && abs(rampFrom.stops - Double(bias)) > 0.02 }

    func exposure(_ now: Double) -> (shutter: Double, iso: Float) {
        guard mode == .auto else { return held }
        let r = ramp(now)
        return program(correctProduct * pow(2, rampFrom.stops * (1 - r) + Double(bias) * r))
    }

    /// Auto program: lowest ISO down to 1/60 s, then ISO up to 1600, then slower shutters to 1/4 s.
    private func program(_ product: Double) -> (shutter: Double, iso: Float) {
        let lo = Double(lens.isoRange.lowerBound), hi = Double(lens.isoRange.upperBound)
        var shutter = max(product / lo, lens.shutterRange.lowerBound), iso = lo
        if shutter > 1.0 / 60 { shutter = 1.0 / 60; iso = product / shutter }
        if iso > min(1600, hi) { iso = min(1600, hi); shutter = product / iso }
        let slowest = min(0.25, lens.shutterRange.upperBound)
        if shutter > slowest { shutter = slowest; iso = product / shutter }
        return (shutter, Float(min(max(iso, lo), hi)))
    }

    /// Stops brighter (+) or darker (−) than a correct exposure of the scene.
    func stops(_ now: Double) -> Double {
        let e = exposure(now)
        return log2(e.shutter * Double(e.iso) / correctProduct)
    }

    /// Bias moves the metering target. In custom mode it changes only this reading, never the picture
    /// (AVCaptureDevice.h, `exposureTargetBias`).
    func targetOffset(_ now: Double) -> Float { Float(stops(now)) - bias }

    mutating func setCustom(shutter: Double, iso: Float) { mode = .custom; held = (shutter, iso) }
    mutating func setLocked(_ now: Double) { held = exposure(now); mode = .locked }
    mutating func setAuto(_ now: Double) { if mode != .auto { rampFrom = (now, stops(now)); mode = .auto } }
    mutating func setBias(_ value: Float, _ now: Double) { rampFrom = (now, stops(now)); bias = value }
    mutating func setScene(_ value: SimScene, _ now: Double) {
        let old = exposure(now)
        scene = value
        if mode == .auto { rampFrom = (now, log2(old.shutter * Double(old.iso) / correctProduct)) }
    }

    // MARK: White balance

    /// Smooth, reversible stand-in for a phone's gain table: more red for cool light, more blue for warm.
    static func gains(kelvin: Double, tint: Double) -> AVCaptureDevice.WhiteBalanceGains {
        let k = kelvin / 5600, t = pow(2, tint / 300)
        return .init(redGain: Float(2.0 * pow(k, 0.6) * t), greenGain: 1, blueGain: Float(1.6 * pow(k, -0.9) * t))
    }

    static func temperatureAndTint(_ g: AVCaptureDevice.WhiteBalanceGains) -> (kelvin: Double, tint: Double) {
        let r = Double(g.redGain / g.greenGain), b = Double(g.blueGain / g.greenGain)
        let k = pow(r / b / 1.25, 1 / 1.5)
        return (k * 5600, 300 * log2(r / (2.0 * pow(k, 0.6))))
    }

    var gains: AVCaptureDevice.WhiteBalanceGains { lockedGains ?? Self.gains(kelvin: scene.kelvin, tint: 0) }
    mutating func lockWhiteBalance(_ g: AVCaptureDevice.WhiteBalanceGains? = nil) { lockedGains = g ?? gains }
    mutating func autoWhiteBalance() { lockedGains = nil }

    // MARK: Picture

    /// Brightness and colour the settings give a neutral, correctly exposed picture. Highlights clip when
    /// the result is written to 8 bits.
    func expose(_ image: CIImage, _ now: Double) -> CIImage {
        var out = image
        let set = Self.temperatureAndTint(gains)
        if abs(set.kelvin - scene.kelvin) > 20 || abs(set.tint) > 1 {
            // Light at the scene's temperature, developed for the temperature the camera is set to.
            out = out.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: set.kelvin, y: set.tint),
                "inputTargetNeutral": CIVector(x: scene.kelvin, y: 0),
            ])
        }
        let ev = stops(now)
        return abs(ev) < 0.01 ? out : out.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: ev])
    }
}
#endif
