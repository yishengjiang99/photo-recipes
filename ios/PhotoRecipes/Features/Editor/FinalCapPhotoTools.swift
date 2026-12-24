import Foundation

/// On-device photo edits. Names and argument rules match FinalCap's photo tools
/// (`NativeToolParser` in the FinalCap iOS app) for the allowlist served to `FinalCap-iOS/42`.
enum FinalCapPhotoOp: Equatable, Sendable {
    case crop(x: Int, y: Int, width: Int, height: Int)
    case rotate(degrees: Double)
    case flipHorizontal
    case flipVertical
    case resize(width: Int, height: Int)
    /// Letterbox to a preset canvas, same as FinalCap `resize_video_preset`.
    case pad(width: Int, height: Int)
    case colorControls(brightness: Double, contrast: Double, saturation: Double)
    case hue(degrees: Double)
    case colorFilter(filter: String, intensity: Double)
    case text(String, x: Int, y: Int, fontSize: Int, color: FinalCapRGBA)
    case outputFormat(String)
}

struct FinalCapRGBA: Equatable, Sendable {
    var r: Double, g: Double, b: Double, a: Double
    static let white = FinalCapRGBA(r: 1, g: 1, b: 1, a: 1)

    private static let named: [String: FinalCapRGBA] = [
        "white": .white,
        "black": FinalCapRGBA(r: 0, g: 0, b: 0, a: 1),
        "red": FinalCapRGBA(r: 1, g: 0, b: 0, a: 1),
        "green": FinalCapRGBA(r: 0, g: 0.5, b: 0, a: 1),
        "lime": FinalCapRGBA(r: 0, g: 1, b: 0, a: 1),
        "blue": FinalCapRGBA(r: 0, g: 0, b: 1, a: 1),
        "yellow": FinalCapRGBA(r: 1, g: 1, b: 0, a: 1),
        "cyan": FinalCapRGBA(r: 0, g: 1, b: 1, a: 1),
        "magenta": FinalCapRGBA(r: 1, g: 0, b: 1, a: 1),
        "orange": FinalCapRGBA(r: 1, g: 0.647, b: 0, a: 1),
        "purple": FinalCapRGBA(r: 0.5, g: 0, b: 0.5, a: 1),
        "pink": FinalCapRGBA(r: 1, g: 0.753, b: 0.796, a: 1),
        "gray": FinalCapRGBA(r: 0.5, g: 0.5, b: 0.5, a: 1),
        "grey": FinalCapRGBA(r: 0.5, g: 0.5, b: 0.5, a: 1),
    ]

    static func parse(_ raw: String) -> FinalCapRGBA? {
        let value = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if let named = named[value] { return named }
        var hex = value
        if hex.hasPrefix("#") { hex.removeFirst() } else if hex.hasPrefix("0x") { hex.removeFirst(2) } else { return nil }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else { return nil }
        if hex.count == 6 {
            return FinalCapRGBA(
                r: Double((v >> 16) & 0xff) / 255,
                g: Double((v >> 8) & 0xff) / 255,
                b: Double(v & 0xff) / 255,
                a: 1
            )
        }
        return FinalCapRGBA(
            r: Double((v >> 24) & 0xff) / 255,
            g: Double((v >> 16) & 0xff) / 255,
            b: Double((v >> 8) & 0xff) / 255,
            a: Double(v & 0xff) / 255
        )
    }
}

struct FinalCapCanvas: Equatable, Sendable {
    var width: Int
    var height: Int

    func applying(_ op: FinalCapPhotoOp) -> FinalCapCanvas {
        var next = self
        switch op {
        case .crop(_, _, let w, let h), .resize(let w, let h), .pad(let w, let h):
            next.width = w
            next.height = h
        case .rotate(let degrees):
            if Self.isQuarterTurn(degrees), Int((degrees / 90).rounded()) % 2 != 0 {
                swap(&next.width, &next.height)
            }
        default:
            break
        }
        return next
    }

    static func isQuarterTurn(_ degrees: Double) -> Bool {
        abs(degrees / 90 - (degrees / 90).rounded()) < 1e-6
    }
}

enum FinalCapPhotoPlan: Equatable {
    case apply(FinalCapPhotoOp)
    case query(String)
}

enum FinalCapPhotoToolError: Equatable, Error {
    case invalidArguments(String)
    case unsupportedOnDevice
    case unsupportedForPhoto

    var code: String {
        switch self {
        case .invalidArguments: return "invalid_arguments"
        case .unsupportedOnDevice: return "unsupported_on_device"
        case .unsupportedForPhoto: return "unsupported_for_photo"
        }
    }
}

enum FinalCapPhotoTools {
    /// Photo tools the live FinalCap schema offers an image session at compatibility build 42.
    static let photoTools: Set<String> = [
        "crop_video", "rotate_video", "flip_video_horizontal", "flip_video_vertical",
        "resize_video", "resize_video_preset", "adjust_brightness", "adjust_contrast",
        "adjust_saturation", "adjust_hue", "apply_color_filter", "add_text",
        "convert_image_format", "get_video_dimensions", "get_supported_formats",
    ]

    static let colorFilters: Set<String> = [
        "red", "green", "blue", "yellow", "cyan", "magenta", "sepia", "grayscale",
        "black_and_white", "invert", "warm", "cool", "vintage",
    ]

    static let presets: [String: (Int, Int)] = [
        "9:16": (1080, 1920), "16:9": (1920, 1080), "1:1": (1080, 1080),
        "2:3": (1080, 1620), "3:2": (1620, 1080),
    ]

    /// Long edge of the result matches the canvas long edge. Dimensions round to even, minimum 2.
    static func scaledPreset(_ size: (Int, Int), to canvas: FinalCapCanvas) -> (Int, Int) {
        let reference = Double(max(size.0, size.1))
        let target = Double(max(canvas.width, canvas.height))
        guard reference > 0, target > 0 else { return size }
        let scale = target / reference
        func even(_ v: Double) -> Int { max(2, Int((v / 2).rounded()) * 2) }
        return (even(Double(size.0) * scale), even(Double(size.1) * scale))
    }

    static func plan(tool: String, arguments a: [String: FinalCapJSON], canvas: FinalCapCanvas) -> Result<FinalCapPhotoPlan, FinalCapPhotoToolError> {
        guard photoTools.contains(tool) else {
            if videoOnlyTools.contains(tool) { return .failure(.unsupportedForPhoto) }
            return .failure(.unsupportedOnDevice)
        }

        func num(_ key: String) -> Double? { a[key]?.doubleValue }
        func bad(_ why: String) -> Result<FinalCapPhotoPlan, FinalCapPhotoToolError> { .failure(.invalidArguments(why)) }
        func op(_ o: FinalCapPhotoOp) -> Result<FinalCapPhotoPlan, FinalCapPhotoToolError> { .success(.apply(o)) }

        switch tool {
        case "get_video_dimensions", "get_supported_formats":
            return .success(.query(tool))

        case "crop_video":
            guard let x = num("x"), let y = num("y"), let w = num("width"), let h = num("height") else { return bad("crop") }
            let (xi, yi, wi, hi) = (Int(x.rounded()), Int(y.rounded()), Int(w.rounded()), Int(h.rounded()))
            guard xi >= 0, yi >= 0, wi >= 2, hi >= 2, xi + wi <= canvas.width, yi + hi <= canvas.height else {
                return bad("crop outside \(canvas.width)x\(canvas.height)")
            }
            return op(.crop(x: xi, y: yi, width: wi, height: hi))

        case "rotate_video":
            guard let angle = num("angle"), abs(angle) <= 3600 else { return bad("angle") }
            return op(.rotate(degrees: angle))

        case "flip_video_horizontal":
            return op(.flipHorizontal)
        case "flip_video_vertical":
            return op(.flipVertical)

        case "resize_video":
            guard var w = num("width").map({ Int($0.rounded()) }), var h = num("height").map({ Int($0.rounded()) }) else {
                return bad("width/height")
            }
            if (w < 0 && h < 0) || w == 0 || h == 0 { return bad("width/height") }
            if w < 0 { w = Int((Double(h) * Double(canvas.width) / Double(max(canvas.height, 1))).rounded()) }
            if h < 0 { h = Int((Double(w) * Double(canvas.height) / Double(max(canvas.width, 1))).rounded()) }
            guard w >= 2, h >= 2, w <= 8192, h <= 8192 else { return bad("size") }
            return op(.resize(width: w, height: h))

        case "resize_video_preset":
            guard let preset = a["preset"]?.stringValue, let size = presets[preset] else { return bad("preset") }
            let scaled = scaledPreset(size, to: canvas)
            return op(.pad(width: scaled.0, height: scaled.1))

        case "adjust_brightness":
            guard let v = num("brightness"), v >= -1, v <= 1 else { return bad("brightness -1..1") }
            return op(.colorControls(brightness: v, contrast: 1, saturation: 1))
        case "adjust_contrast":
            guard let v = num("contrast"), v >= 0, v <= 3 else { return bad("contrast 0..3") }
            return op(.colorControls(brightness: 0, contrast: v, saturation: 1))
        case "adjust_saturation":
            guard let v = num("saturation"), v >= 0, v <= 3 else { return bad("saturation 0..3") }
            return op(.colorControls(brightness: 0, contrast: 1, saturation: v))
        case "adjust_hue":
            guard let v = num("degrees"), abs(v) <= 360 else { return bad("degrees") }
            return op(.hue(degrees: v))

        case "apply_color_filter":
            guard var filter = a["filter"]?.stringValue?.lowercased()
                .replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_") else { return bad("filter") }
            switch filter {
            case "gray", "greyscale", "monochrome": filter = "grayscale"
            case "b&w", "bw": filter = "black_and_white"
            case "negative": filter = "invert"
            default: break
            }
            guard colorFilters.contains(filter) else { return bad("filter") }
            let intensity: Double?
            if a["intensity"] == nil || a["intensity"] == .null {
                intensity = 1
            } else {
                intensity = num("intensity")
            }
            guard let intensity, intensity >= 0, intensity <= 1 else { return bad("intensity 0..1") }
            return op(.colorFilter(filter: filter, intensity: intensity))

        case "add_text":
            guard let text = a["text"]?.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.count <= 500 else { return bad("text") }
            let x = num("x").map { Int($0.rounded()) } ?? 10
            let y = num("y").map { Int($0.rounded()) } ?? 10
            let size = num("fontsize").map { Int($0.rounded()) } ?? 24
            guard size >= 4, size <= 500 else { return bad("fontsize") }
            let colorName = a["color"]?.stringValue ?? "white"
            guard let color = FinalCapRGBA.parse(colorName.isEmpty ? "white" : colorName) else { return bad("color") }
            return op(.text(text, x: x, y: y, fontSize: size, color: color))

        case "convert_image_format":
            guard var f = a["format"]?.stringValue?.lowercased() else { return bad("format") }
            if f == "jpeg" { f = "jpg" }
            guard f == "jpg" || f == "png" else { return .failure(.unsupportedOnDevice) }
            return op(.outputFormat(f))

        default:
            return .failure(.unsupportedOnDevice)
        }
    }

    /// Tools that are meaningful on a recording and rejected for a still, matching FinalCap photo rules.
    static let videoOnlyTools: Set<String> = [
        "trim_video", "adjust_speed", "adjust_audio_volume", "audio_fade",
        "generate_captions", "lyric_captions", "convert_video_format",
        "youtube_soundtrack", "add_soundtrack",
    ]
}
