import Foundation

/// Later book pages plus iOS-only rear-camera / video library packs. Like
/// `SelfiePresets`, these recipes are not in `src/data/presets.ts`, the server
/// recommender, or the Auto Optimize scorer. `CameraSession.apply(recipe:)`
/// routes them here so Library / picker Apply writes real camera dials.
enum ScenePresets {

    enum Pack: String, CaseIterable, Identifiable {
        case book
        case everyday
        case night
        case colorLooks
        case video

        var id: String { rawValue }

        var title: String {
            switch self {
            case .book: return "More from the book"
            case .everyday: return "Everyday"
            case .night: return "Night"
            case .colorLooks: return "Color looks"
            case .video: return "Video"
            }
        }
    }

    struct Preset: Equatable {
        var recipeId: String
        var pack: Pack
        /// Capture targets written through `CameraSession.applyPhoneTargets`.
        var targets: PhoneTargets
        /// Creative Look id from `CreativeLookCatalog.v1Ids`. Nil means no look.
        var lookId: String? = nil
        var lookIntensity: Double = CreativeLookCatalog.defaultIntensity
        /// HSL grade written with `setColorGrade`. Identity clears a previous pack grade.
        var colorGrade: ColorGrade = .identity
        var mediaMode: MediaMode = .photo
        /// Slowest shutter the recipe wants (seconds). ISO rises to keep the photo as bright.
        var shutterFloorSeconds: Double? = nil
        /// Highest ISO the recipe wants. The shutter lengthens to keep the photo as bright.
        var isoCap: Float? = nil
        /// Long exposure on a tripod (`RecipeExposureSolver.Request.isTripod`).
        var tripod: Bool = false
        /// Flip to the rear camera before writing dials.
        var switchToRear: Bool = true
        /// Meter + focus on a detected face (talking-head / pets).
        var meterOnFace: Bool = false
        /// Hold the current white balance once AE settles (video looks, indoor light).
        var lockWhiteBalanceAfterAE: Bool = false
        /// Use the rear lens that focuses closest (`CloseFocusPolicy`).
        var closeFocus: Bool = false
        /// Turn the rule-of-thirds grid on (architecture).
        var showGrid: Bool = false
        /// Coach note appended after apply (tripod, freeze, etc.).
        var applyNote: String? = nil
        /// After the lens switch, hold the settled shutter and ISO (panorama).
        var lockCurrentExposure: Bool = false

        /// Rules `RecipeExposureSolver` has to meet. Nil when auto exposure with the EV
        /// offset is enough.
        var exposureRequest: RecipeExposureSolver.Request? {
            guard targets.shutter != nil || shutterFloorSeconds != nil || isoCap != nil else { return nil }
            return .init(
                ev: targets.ev.flatMap { RecipeCameraMapper.parseEV($0) }.map(Double.init) ?? 0,
                shutterSeconds: targets.shutter.flatMap { RecipeCameraMapper.parseShutter($0) },
                shutterFloorSeconds: shutterFloorSeconds,
                isoCap: isoCap ?? targets.iso.flatMap { RecipeCameraMapper.parseISO($0) },
                isTripod: tripod)
        }
    }

    /// What "low ISO" may rise to in a recipe that asks for a slow shutter.
    static let lowISO: Float = 200

    static let all: [Preset] = book + everyday + night + colorLooks + video

    /// Later book pages. Real dials where the phone can set them; long shutters
    /// stop at the active format's maximum and at what the light allows.
    static let book: [Preset] = [
        Preset(
            recipeId: "panorama-fit-all",
            pack: .book,
            targets: PhoneTargets(
                focusMode: "locked",
                cameraDevice: "ultrawide"
            ),
            applyNote: "Widest rear lens, focus locked, exposure held so each frame matches. ProTune does not stitch panoramas.",
            lockCurrentExposure: true
        ),
        Preset(
            recipeId: "smooth-water-reflections",
            pack: .book,
            targets: PhoneTargets(
                shutter: "3",
                iso: "100",
                focusMode: "continuous"
            ),
            isoCap: 200,
            tripod: true,
            applyNote: "Tripod, the longest shutter this phone allows, low ISO. Daylight needs an ND filter; blue hour is easier."
        ),
        Preset(
            recipeId: "motion-blur-water",
            pack: .book,
            targets: PhoneTargets(
                shutter: "1/4",
                iso: "100",
                focusMode: "continuous"
            ),
            isoCap: 200,
            tripod: true,
            applyNote: "Tripod, 1/4s shutter, low ISO. Slow toward 1/2s if the water still looks frozen. ProTune does not record Live Photos."
        ),
        Preset(
            recipeId: "capture-lightning",
            pack: .book,
            targets: PhoneTargets(
                shutter: "5",
                iso: "100",
                focusMode: "continuous"
            ),
            // No higher cap: metering a black sky would raise ISO and blow out the bolt.
            tripod: true,
            applyNote: "Shoot from a safe sheltered location. Tripod, the longest shutter this phone allows, ISO 100. Take many frames."
        ),
        Preset(
            recipeId: "shoot-sunset",
            pack: .book,
            targets: PhoneTargets(
                ev: "-1.0",
                focusMode: "continuous"
            ),
            applyNote: "−1.0 EV holds sunset highlights. Low ISO and a 1/8s start are guidance; check the histogram. This does not lock the warm white balance used by Golden Hour & Sunset."
        ),
    ]

    static let everyday: [Preset] = [
        Preset(
            recipeId: "everyday-golden-hour",
            pack: .everyday,
            targets: PhoneTargets(
                ev: "-1.0",
                whiteBalance: .temperatureTint(temperature: 6000, tint: 8),
                focusMode: "continuous"
            ),
            lookId: "goldenHour",
            colorGrade: ColorGrade(hueDegrees: 6, saturation: 1.10, luminosity: 0.02),
            applyNote: "WB locked near 6000K so auto-WB does not neutralize sunset color. −1.0 EV protects sky highlights."
        ),
        Preset(
            recipeId: "everyday-food-cafe",
            pack: .everyday,
            targets: PhoneTargets(
                ev: "+0.3",
                whiteBalance: .mode("auto"),
                focusMode: "continuous"
            ),
            lookId: "warmGlow",
            colorGrade: ColorGrade(hueDegrees: 4, saturation: 1.12, luminosity: 0.04),
            lockWhiteBalanceAfterAE: true,
            applyNote: "+0.3 EV, white balance matched to the room and held, then Warm Glow and a light color lift."
        ),
        Preset(
            recipeId: "everyday-pets-kids",
            pack: .everyday,
            targets: PhoneTargets(
                focusMode: "continuous"
            ),
            shutterFloorSeconds: 1.0 / 250.0,
            meterOnFace: true,
            applyNote: "Shutter 1/250s or faster. Outdoors it is usually 1/500s or faster on its own."
        ),
        Preset(
            recipeId: "everyday-macro-detail",
            pack: .everyday,
            targets: PhoneTargets(
                focusMode: "continuous"
            ),
            shutterFloorSeconds: 1.0 / 125.0,
            closeFocus: true,
            applyNote: "Continuous focus, and a shutter of 1/125s or faster to counter hand shake at close range."
        ),
        Preset(
            recipeId: "everyday-architecture",
            pack: .everyday,
            targets: PhoneTargets(
                ev: "-0.3",
                whiteBalance: .mode("auto"),
                focusMode: "continuous",
                cameraDevice: "wide"
            ),
            lookId: "crispCool",
            lockWhiteBalanceAfterAE: true,
            showGrid: true,
            applyNote: "1× wide lens, thirds grid, −0.3 EV for windows, white balance matched to the room and held."
        ),
    ]

    static let night: [Preset] = [
        Preset(
            recipeId: "night-neon-street",
            pack: .night,
            targets: PhoneTargets(
                ev: "-0.7",
                whiteBalance: .temperatureTint(temperature: 4500, tint: 10),
                focusMode: "continuous",
                lowLightBoost: true
            ),
            lookId: "loFiPunch",
            colorGrade: ColorGrade(hueDegrees: -8, saturation: 1.18, luminosity: -0.02),
            isoCap: 1600,
            applyNote: "−0.7 EV holds neon and streetlights. Stronger color across the whole photo."
        ),
        Preset(
            recipeId: "night-candlelight",
            pack: .night,
            targets: PhoneTargets(
                whiteBalance: .temperatureTint(temperature: 3200, tint: 12),
                focusMode: "continuous",
                lowLightBoost: true
            ),
            lookId: "warmGlow",
            colorGrade: ColorGrade(hueDegrees: 5, saturation: 1.06, luminosity: 0.02),
            shutterFloorSeconds: 1.0 / 30.0,
            isoCap: 3200,
            applyNote: "Shutter 1/30s or faster for handheld, and warm white balance so candlelight does not turn gray."
        ),
        Preset(
            recipeId: "night-light-trails",
            pack: .night,
            targets: PhoneTargets(
                shutter: "2",
                iso: "100",
                whiteBalance: .temperatureTint(temperature: 4000, tint: 0),
                focusMode: "continuous"
            ),
            isoCap: 200,
            tripod: true,
            applyNote: "Tripod, the longest shutter this phone allows, low ISO. Trails are short, so pick fast traffic close to you."
        ),
    ]

    static let colorLooks: [Preset] = [
        Preset(
            recipeId: "look-street-bw",
            pack: .colorLooks,
            targets: PhoneTargets(
                ev: "-0.3",
                focusMode: "continuous"
            ),
            lookId: "monoInk",
            // Mono Ink's contrast turns everything darker than mid gray solid black at 100%.
            // The grade removes the color, so the look only has to add contrast.
            lookIntensity: 0.30,
            colorGrade: ColorGrade(hueDegrees: 0, saturation: 0, luminosity: 0),
            shutterFloorSeconds: 1.0 / 250.0,
            applyNote: "Black and white, Mono Ink at 30% for contrast, shutter 1/250s or faster, −0.3 EV for deeper shadows."
        ),
        Preset(
            recipeId: "look-moody-overcast",
            pack: .colorLooks,
            targets: PhoneTargets(
                ev: "-0.5",
                // Below the ~6500K of gray daylight = a cool photo. Moody Film warms it back a little.
                whiteBalance: .temperatureTint(temperature: 5000, tint: -4),
                focusMode: "continuous"
            ),
            lookId: "moodyFilm",
            colorGrade: ColorGrade(hueDegrees: -6, saturation: 0.88, luminosity: -0.04),
            applyNote: "−0.5 EV, cool 5000K white balance, muted color, slightly darker."
        ),
        Preset(
            recipeId: "look-warm-film",
            pack: .colorLooks,
            targets: PhoneTargets(
                whiteBalance: .temperatureTint(temperature: 6000, tint: 10),
                focusMode: "continuous"
            ),
            lookId: "filmGrain",
            colorGrade: ColorGrade(hueDegrees: 8, saturation: 1.08, luminosity: 0.02),
            applyNote: "Warm 6000K white balance, Film Grain, and a small hue shift across the whole photo."
        ),
    ]

    static let video: [Preset] = [
        Preset(
            recipeId: "video-cinematic",
            pack: .video,
            targets: PhoneTargets(
                shutter: "1/48",
                whiteBalance: .mode("auto"),
                focusMode: "continuous",
                frameRate: 24
            ),
            lookId: "blockbuster",
            mediaMode: .video,
            lockWhiteBalanceAfterAE: true,
            applyNote: "Video mode, 24 fps, 1/48s (180° shutter), faster in bright light. White balance held after exposure settles."
        ),
        Preset(
            recipeId: "video-concert-stage",
            pack: .video,
            targets: PhoneTargets(
                ev: "-1.0",
                whiteBalance: .mode("auto"),
                focusMode: "continuous",
                frameRate: 30
            ),
            lookId: "loFiPunch",
            mediaMode: .video,
            lockWhiteBalanceAfterAE: true,
            applyNote: "Video mode, −1.0 EV for stage LEDs, WB locked so auto-WB does not chase the lights."
        ),
        Preset(
            recipeId: "video-talking-head",
            pack: .video,
            targets: PhoneTargets(
                whiteBalance: .mode("auto"),
                focusMode: "continuous",
                frameRate: 30
            ),
            lookId: "warmGlow",
            lookIntensity: 0.40,
            mediaMode: .video,
            switchToRear: false,
            meterOnFace: true,
            lockWhiteBalanceAfterAE: true,
            applyNote: "Video mode, face-weighted exposure, WB held for steady skin tones."
        ),
    ]

    static func preset(recipeId: String) -> Preset? {
        all.first { $0.recipeId == recipeId }
    }

    static func contains(recipeId: String) -> Bool {
        preset(recipeId: recipeId) != nil
    }

    static func pack(for recipeId: String) -> Pack? {
        preset(recipeId: recipeId)?.pack
    }
}

/// Which rear lens a close-up recipe should use, from what each lens can focus on.
/// Both choices crop to 2×: on the ultrawide that frames like the 1× lens, and on
/// the wide it fills the frame from further away, where the lens can still focus.
enum CloseFocusPolicy {
    struct Lens: Equatable {
        var autofocus: Bool
        /// `AVCaptureDevice.minimumFocusDistance` in millimetres, nil when unknown.
        var minimumFocusMM: Int?
    }

    struct Choice: Equatable {
        var lens: CameraSession.LensChoice
        var zoom: Double
        var note: String
        /// Shown on the finder when the user has to do something.
        var notice: String?
    }

    static func choose(ultraWide: Lens?, wide: Lens?) -> Choice {
        if let ultraWide, ultraWide.autofocus,
           (ultraWide.minimumFocusMM ?? 0) < (wide?.minimumFocusMM ?? .max) {
            let from = ultraWide.minimumFocusMM.map { ", focuses from about \(centimetres($0)) cm" } ?? ""
            return Choice(lens: .ultraWide, zoom: 2, note: "Ultrawide lens at 2×\(from). Frames like the 1× lens.")
        }
        let distance = wide?.minimumFocusMM.map { "\(centimetres($0)) cm" } ?? "a hand’s length"
        return Choice(
            lens: .wide, zoom: 2,
            note: "1× lens at 2×, because this phone’s ultrawide cannot focus closer.",
            notice: "Stay at least \(distance) away. 2× zoom fills the frame from there.")
    }

    private static func centimetres(_ mm: Int) -> Int { max(1, Int((Double(mm) / 10).rounded(.up))) }
}

/// Pure 180° shutter rule for the video presets.
/// No AVFoundation types — unit-tested on CI.
enum ScenePresetExposurePolicy {
    /// 180° shutter: duration = 1 / (2 × fps). Non-finite fps falls back to 24.
    static func cinematicShutterSeconds(fps: Double) -> Double {
        let safe = (fps.isFinite && fps > 0) ? fps : 24
        return 1.0 / (2.0 * safe)
    }
}
