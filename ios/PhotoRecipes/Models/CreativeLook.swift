import Foundation

/// Capture grade (V1 look pack + selfie pack). Baked into preview + still when intensity > 0 — not a beauty filter.
struct CreativeLook: Codable, Hashable, Identifiable {
    var id: String
    /// Blend 0…1 (0 = identity, 1 = full look). Default when agent omits: 0.55.
    var intensity: Double?

    enum CodingKeys: String, CodingKey { case id, intensity }

    init(id: String, intensity: Double? = nil) {
        self.id = id
        if let intensity {
            self.intensity = min(max(intensity, 0), 1)
        } else {
            self.intensity = nil
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        if let d = try? c.decodeIfPresent(Double.self, forKey: .intensity) {
            intensity = min(max(d, 0), 1)
        } else if let i = try? c.decodeIfPresent(Int.self, forKey: .intensity) {
            intensity = min(max(Double(i), 0), 1)
        } else {
            intensity = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(intensity, forKey: .intensity)
    }

    /// Resolved intensity for UI / preview (agent default ~0.55).
    var resolvedIntensity: Double { intensity ?? CreativeLookCatalog.defaultIntensity }

    var displayName: String { CreativeLookCatalog.displayName(for: id) }
    var craftSentence: String { CreativeLookCatalog.craftSentence(for: id) }
}

/// A labelled group of look ids in the Looks grid.
struct LookSection: Equatable, Identifiable {
    let id: String
    let title: String
    let lookIds: [String]
}

enum CreativeLookCatalog {
    static let defaultIntensity: Double = 0.55
    /// Auto Optimize's silent apply. Manual picks, the suggested-look chip,
    /// and voice-forced looks keep `defaultIntensity` (0.55). External
    /// telemetry (Dec 21–28) showed `look_undone` on 45% of AO runs when
    /// the auto look landed at 0.45–0.55 on top of an HSL grade.
    static let autoApplyIntensity: Double = 0.28

    /// Caps a suggested look to the auto-apply strength. Never raises a
    /// look that was already subtler than the cap.
    static func forAutoApply(_ look: CreativeLook) -> CreativeLook {
        var copy = look
        copy.intensity = min(look.resolvedIntensity, autoApplyIntensity)
        return copy
    }

    /// Exact V1 ids from server `V1_CREATIVE_LOOK_IDS` / design-handoff-capabilities-comms-v1.
    /// The voice utterance matrix (`ApplyFiltersIntent.lookUtteranceMatrix`) covers exactly these.
    static let v1Ids: [String] = [
        "crispCool", "warmGlow", "warmPop", "editorialRed", "softVintage", "monoInk",
        "goldenHour", "loFiPunch", "tealOrange", "blockbuster", "moodyFilm", "coolBlue",
        "softDream", "filmGrain",
    ]

    /// Selfie preset pack (front camera) — server `SELFIE_CREATIVE_LOOK_IDS`.
    /// Global grade + face-aware still retouch (`SelfieRetouchEngine`): light and texture
    /// choices only — no reshaping, slimming, eye enlarging or skin-tone lightening.
    static let selfieIds: [String] = [
        "selfieNatural", "selfieGlow", "selfieStudio", "selfieLowLight", "selfiePortrait",
    ]

    /// Every bakeable id — server `CREATIVE_LOOK_IDS` (V1 pack + selfie pack).
    static let allIds: [String] = v1Ids + selfieIds

    static let displayNames: [String: String] = [
        "crispCool": "Crisp Cool",
        "warmGlow": "Warm Glow",
        "warmPop": "Warm Pop",
        "editorialRed": "Editorial Red",
        "softVintage": "Soft Vintage",
        "monoInk": "Mono Ink",
        "goldenHour": "Golden Hour",
        "loFiPunch": "Lo-Fi Punch",
        "tealOrange": "Teal & Orange",
        "blockbuster": "Blockbuster",
        "moodyFilm": "Moody Film",
        "coolBlue": "Cool Blue",
        "softDream": "Soft Dream",
        "filmGrain": "Film Grain",
        "selfieNatural": "Natural Light",
        "selfieGlow": "Soft Glow",
        "selfieStudio": "Studio Crisp",
        "selfieLowLight": "Low Light",
        "selfiePortrait": "Portrait Blur",
    ]

    /// One craft sentence for Teach — capture grade language, never “filter” / beauty.
    static let craftSentences: [String: String] = [
        "crispCool": "Cool contrast for overcast steel and clean edges.",
        "warmGlow": "Gentle warmth that lifts midtones without washing skin.",
        "warmPop": "Punchy warm grade for golden subjects and street color.",
        "editorialRed": "Editorial red bias for fashion / product stills.",
        "softVintage": "Soft faded curve — quiet nostalgia, not a beauty pass.",
        "monoInk": "High-contrast monochrome ink for graphic silhouettes.",
        "goldenHour": "Golden warmth with a soft sky lift for late light.",
        "loFiPunch": "Lo-fi contrast punch with a quiet edge vignette feel.",
        "tealOrange": "Complementary teal shadows / orange midtones — cinema grade.",
        "blockbuster": "Wide cinematic contrast with cool shadow hold.",
        "moodyFilm": "Lower mid key, filmic curve, restrained chroma.",
        "coolBlue": "Cool blue cast with crisp shadow separation.",
        "softDream": "Soft lift and dreamy low contrast for haze / mist.",
        "filmGrain": "Subtle grain texture plus a mild film curve.",
        "selfieNatural": "Face-weighted exposure, a touch of warmth and softer light under the eyes — your skin texture stays.",
        "selfieGlow": "Brighter key and soft highlight glow on skin, like window light bouncing back at you.",
        "selfieStudio": "Clean studio-style light: white balance held, crisp eyes and hair, a quieter background.",
        "selfieLowLight": "Low-light selfie: front flash when the phone has it, calmer noise and gentle texture.",
        "selfiePortrait": "Portrait light with the background softened so your face carries the frame.",
    ]

    static func displayName(for id: String) -> String {
        displayNames[id] ?? id
    }

    static func craftSentence(for id: String) -> String {
        craftSentences[id] ?? "Capture grade for this light — intensity blends the look into preview and still."
    }

    static func isKnown(_ id: String) -> Bool {
        allIds.contains(id)
    }

    /// Selfie pack ids route through `SelfieRetouchEngine` on stills.
    static func isSelfie(_ id: String) -> Bool {
        selfieIds.contains(id)
    }

    /// Looks-grid sections for the Controls drawer: the 14 capture grades, then the
    /// 5-look selfie pack (or selfie first when the front camera is active). Every
    /// catalog id appears exactly once, in catalog order, so sections stay stable
    /// when a look is applied — the active look is highlighted in place, not moved.
    static func lookSections(selfieFirst: Bool = false) -> [LookSection] {
        let capture = LookSection(id: "capture", title: "Capture grades", lookIds: allIds.filter { !isSelfie($0) })
        let selfie = LookSection(id: "selfie", title: "Selfie", lookIds: allIds.filter { isSelfie($0) })
        return selfieFirst ? [selfie, capture] : [capture, selfie]
    }

    static var catalog: [CreativeLook] {
        allIds.map { CreativeLook(id: $0, intensity: defaultIntensity) }
    }
}
