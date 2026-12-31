import Foundation

/// Faithful port of `src/data/presets.ts` (the ten `core` recipes — do not invent more there),
/// plus later book pages in `book` and iOS-only library packs: front-camera `selfie`
/// (`SelfiePresets`) and rear/video packs (`everyday`, `night`, `colorLooks`, `video` —
/// see `ScenePresets`). Pack and later-book recipes route through `CameraSession.apply(recipe:)`;
/// they are not in the server recommender catalog and never chosen by Auto Optimize scoring.
/// `core` stays 1:1 with the web catalog and the scorer.
enum BundledPresets {
    static let core: [Recipe] = [
        leadingLines,
        minimalistPhotos,
        exposureTriangleCheatsheet,
        sharpAndInFocus,
        portraitPop,
        sharpFrontToBack,
        blurMovingSubjects,
        panningSharpSubject,
        getDownLow,
        hdrBrightsDarks,
    ]

    /// Later pages from the same book. Kept out of `core` so the web catalog,
    /// recommender, and Auto Optimize scorer stay on the original ten recipes.
    static let book: [Recipe] = [
        panoramaFitAll,
        smoothWaterReflections,
        motionBlurWater,
        captureLightning,
        shootSunset,
    ]

    /// Front-camera selfie pack — one recipe per `SelfiePresets` look.
    static let selfie: [Recipe] = [
        selfieNaturalLight,
        selfieSoftGlow,
        selfieStudioCrisp,
        selfieLowLight,
        selfiePortraitBlur,
    ]

    /// Everyday iPhone scenes — rear camera (`ScenePresets.everyday`).
    static let everyday: [Recipe] = [
        everydayGoldenHour,
        everydayFoodCafe,
        everydayPetsKids,
        everydayMacroDetail,
        everydayArchitecture,
    ]

    /// Night & low light, rear camera (`ScenePresets.night`).
    static let night: [Recipe] = [
        nightNeonStreet,
        nightCandlelight,
        nightLightTrails,
    ]

    /// Color & film-style looks (`ScenePresets.colorLooks`).
    static let colorLooks: [Recipe] = [
        lookStreetBW,
        lookMoodyOvercast,
        lookWarmFilm,
    ]

    /// Video-mode presets (`ScenePresets.video`).
    static let video: [Recipe] = [
        videoCinematic,
        videoConcertStage,
        videoTalkingHead,
    ]

    static let all: [Recipe] = core + book + selfie + everyday + night + colorLooks + video

    static func recipe(id: String) -> Recipe? {
        all.first { $0.id == id }
    }

    static let allTags: [TechniqueTag] = TechniqueTag.allCases

    /// Library / picker sections. `core` stays first and unmixed with the iOS-only packs.
    struct LibrarySection: Identifiable, Equatable {
        var id: String
        var title: String
        var recipes: [Recipe]
    }

    static let librarySections: [LibrarySection] = [
        LibrarySection(id: "core", title: "Book basics", recipes: core),
        LibrarySection(id: "book", title: "More from the book", recipes: book),
        LibrarySection(id: "selfie", title: "Selfie", recipes: selfie),
        LibrarySection(id: "everyday", title: "Everyday", recipes: everyday),
        LibrarySection(id: "night", title: "Night", recipes: night),
        LibrarySection(id: "colorLooks", title: "Color looks", recipes: colorLooks),
        LibrarySection(id: "video", title: "Video", recipes: video),
    ]

    /// Later book pages + selfie + everyday + night + color looks + video.
    /// Never scored by Auto Optimize. Core ids stay selectable by the scorer rules.
    static func isIOSOnlyLibraryRecipe(_ id: String) -> Bool {
        id.hasPrefix("selfie-") || ScenePresets.contains(recipeId: id)
    }

    // MARK: - Page 12

    static let leadingLines = Recipe(
        id: "leading-lines",
        page: 12,
        title: "Point to Your Main Subject With Leading Lines",
        blurb: "Pull the viewer's eye from the foreground into the background — rock formations, branches, waves, light and shadows.",
        whenToUse: "Any landscape or scene where you can find a naturally occurring line — or a series of parallel lines — to aim at your main subject. Curved leading lines are the best.",
        tags: [.composition],
        gear: [.camera, .phone],
        dials: DialSettings(
            mode: .auto,
            notes: "Composition over exposure settings; deep focus helps."
        ),
        steps: [
            "Search for a naturally occurring line or series of parallel lines. Use any and all aspects of the landscape.",
            "Position yourself so the lines will emerge out of the foreground of your image.",
            "Avoid lines that run out of your photo on the side. The viewer's eye will leave with it.",
            "Your leading lines should point towards the main subject.",
        ],
        tips: [
            "A leading line can be rock formations, trees reaching to the sky, branches, breaking waves, or even light and shadows.",
            "Curved leading lines are the best.",
            "Lines should start in the foreground and point at the subject — never let them run out the side.",
        ],
        equipmentChecklist: [
            "Camera or phone",
            "Rule-of-thirds grid on",
        ],
        phoneTip: "Turn on the rule-of-thirds grid and place the subject where a leading line meets a third line."
    )

    // MARK: - Page 16

    static let minimalistPhotos = Recipe(
        id: "minimalist-photos",
        page: 16,
        title: "Minimalist Photos Win the Awards",
        blurb: "Simple, uncluttered, non-busy images that convey one simple message — the kind that wins photo contests.",
        whenToUse: "When you find one simple thing that stands out from its surroundings — a lone tree on a horizon line, a single shape in fog. Best in gloomy weather or the blue hour.",
        tags: [.composition],
        gear: [.camera, .phone],
        dials: DialSettings(
            mode: .auto,
            notes: "Expose for the mood; underexpose slightly at blue hour."
        ),
        steps: [
            "Search for one simple thing that stands out from its surroundings. Non-busy surroundings are the best.",
            "Use the rule of thirds: place the main subject on a third line. If the subject faces one direction, have it face into, and not out of, your photo.",
            "Use weather to your advantage. Minimalist photos look great in gloomy weather or when the light is low during the blue hour (the 30 minutes after the sun sets).",
        ],
        tips: [
            "One subject, one message — remove everything else from the frame.",
            "A single tree on a horizon line with nothing behind it is the classic.",
            "Blue hour (30 minutes after sunset) gives low, moody light.",
            "If the subject faces a direction, leave space in front of it.",
        ],
        equipmentChecklist: [
            "Camera or phone",
            "Rule-of-thirds grid on",
        ]
    )

    // MARK: - Page 20

    static let exposureTriangleCheatsheet = Recipe(
        id: "exposure-triangle-cheatsheet",
        page: 20,
        title: "The Camera Settings Cheat Sheet",
        blurb: "The exposure triangle on one card: aperture, ISO, and shutter speed — change one, compensate with another.",
        whenToUse: "Reference card for any shoot. Read before you touch the dials: understand what each setting does so you can leave auto mode behind.",
        tags: [],
        gear: [.camera],
        dials: DialSettings(
            mode: .auto,
            notes: "Reference card — no single dial setting; it explains the triangle."
        ),
        steps: [
            "There are three essential settings you can adjust: ISO, shutter speed, and aperture. If you change one, you will need to compensate by changing another.",
            "If you use auto mode, your camera is making all these decisions for you. Don't use auto mode. You are not a beginner. You have this book.",
        ],
        tips: [
            "Aperture f/22 → f/2.8: small aperture keeps the image darker with deep focus; large aperture brightens it with shallow focus.",
            "ISO 100 → 4000: adds \"fake light\" to a dark image, but too much ISO introduces noise (graininess).",
            "Shutter 1/1000 → 1/30: fast speeds darken the image and freeze motion; slow speeds brighten it and blur motion.",
        ],
        equipmentChecklist: [
            "Camera",
            "This card",
        ],
        subVariants: [
            SubVariant(
                id: "cheatsheet-aperture",
                label: "Aperture",
                description: "Controls how much of your scene is in focus.",
                dials: DialSettings(
                    mode: .aperturePriority,
                    aperture: "small f-stop → shallow focus",
                    notes: "Sharp foreground + blurred background: use a small f-stop number."
                ),
                tips: [
                    "Small f-stop number = blurred background, subject pops.",
                    "Large f-stop number = more of the scene in focus.",
                ]
            ),
            SubVariant(
                id: "cheatsheet-iso",
                label: "ISO",
                description: "Sensor sensitivity — \"fake light\" with a noise cost.",
                dials: DialSettings(
                    mode: .manual,
                    iso: "as low as the light allows",
                    notes: "Raise ISO to brighten a dark image; watch for graininess."
                ),
                tips: [
                    "ISO 100 in sun, 160–400 in shade, 1600+ at night.",
                    "Increasing ISO too much introduces noise into the image.",
                ]
            ),
            SubVariant(
                id: "cheatsheet-shutter",
                label: "Shutter speed",
                description: "How long the sensor sees light — freezes or blurs motion.",
                dials: DialSettings(
                    mode: .shutterPriority,
                    shutter: "1/1000 freeze → 1/30 blur",
                    notes: "Fast darkens; slow brightens."
                ),
                tips: [
                    "Fast shutter (1/1000) darkens the image and freezes motion.",
                    "Slow shutter (1/30) brightens the image and blurs motion.",
                ]
            ),
        ]
    )

    // MARK: - Page 24

    static let sharpAndInFocus = Recipe(
        id: "sharp-and-in-focus",
        page: 24,
        title: "Sharp and in Focus",
        blurb: "Take control of focus: turn off multi-point, put a single focus point exactly where it matters — on the eyes.",
        whenToUse: "Portraits, pets, wildlife, any subject where the camera's multi-point focus might pick the wrong element. You are smarter than the camera.",
        tags: [.depthOfField],
        gear: [.camera, .phone],
        dials: DialSettings(
            mode: .aperturePriority,
            aperture: "high f-stop for more in focus",
            notes: "Single-point focus; high f-stop trades light for depth of field (see cheat sheet, page 20)."
        ),
        steps: [
            "On a phone camera, you can tap the element to be used as the focus point. On a camera, turn on single point focus (google your camera's model to learn how to do this).",
            "Determine exactly what element in the frame needs to be sharp. If your subject is a person or animal, choose the eyes. Set the focus point on them.",
            "Use your aperture to set the desired amount of depth of field. A high f-stop number will result in more elements being in sharp focus, but there are trade offs that come with that. See the camera settings cheat sheet on page 20.",
        ],
        tips: [
            "Multi-point focus lets the camera guess — single-point focus lets you decide.",
            "For people and animals, always focus on the eyes.",
            "Zoom in tight after the shot to verify the face is truly sharp.",
        ],
        equipmentChecklist: [
            "Camera or phone",
        ],
        phoneTip: "Tap the element on your phone screen to set the focus point exactly where you want it."
    )

    // MARK: - Page 26

    static let portraitPop = Recipe(
        id: "portrait-pop",
        page: 26,
        title: "Make a Portrait Pop by Blurring the Background",
        blurb: "Blur the background so distractions melt away and the subject pops off the screen.",
        whenToUse: "Portraits of people (or pets) where the background competes with the subject. Widest aperture + zoom + eye focus.",
        tags: [.depthOfField],
        gear: [.camera, .phone],
        dials: DialSettings(
            mode: .aperturePriority,
            aperture: "smallest f-stop (wide open)",
            notes: "Widest aperture + most zoom + single-point focus on the eyes."
        ),
        steps: [
            "Use aperture priority mode with the camera's smallest f-stop number.",
            "To magnify the effect even more, use the most possible zoom on your lens.",
            "Use single point focus and be sure to focus on one of the eyes.",
            "Take the photo and zoom in tight on the image to ensure the face is fully in focus. It is easy for the face to come out with a soft focus, and you don't want that.",
        ],
        tips: [
            "Smallest f-stop number = most background blur.",
            "More zoom = stronger blur effect.",
            "Focus on the eyes — soft-focus faces ruin the shot.",
            "After shooting, zoom in tight to verify the face is fully sharp.",
        ],
        equipmentChecklist: [
            "Camera or phone",
        ],
        phoneTip: "Cell phone cameras often have a portrait mode that will help create this effect."
    )

    // MARK: - Page 28

    static let sharpFrontToBack = Recipe(
        id: "sharp-front-to-back",
        page: 28,
        title: "Sharp from Front to Back",
        blurb: "Plan maximum depth of field so everything from foreground rocks to distant skyline stays sharp.",
        whenToUse: "Landscapes and scenes that must be sharp from the near foreground all the way to the background. Plan ahead so you are not disappointed when you review at home.",
        tags: [.depthOfField],
        gear: [.camera, .phone, .tripod, .flash],
        dials: DialSettings(
            mode: .aperturePriority,
            aperture: "f/11–f/16",
            shutter: "auto (tripod if <1/200s)",
            iso: "as needed",
            notes: "Do not go above f/16 — diffraction softens the image."
        ),
        steps: [
            "Use aperture priority with a high f-stop number to get the longest possible depth of field. Try not to go above f/16 because a softness called diffraction will be introduced into the image.",
            "Use single-point focus and focus on an object that is about one third into your frame. This is the simplest way of using hyperfocal distance for maximum sharpness front to back.",
            "Because the aperture value is high, this darkens the image. Your camera will compensate by setting a long shutter speed — use a tripod if the shutter speed is slower than 1/200 of a second.",
        ],
        tips: [
            "Stay at or below f/16 to avoid diffraction softness.",
            "Focus about ⅓ into the frame (hyperfocal shortcut).",
            "Tripod when shutter drops below 1/200s.",
        ],
        equipmentChecklist: [
            "Camera or phone",
            "Tripod (if shutter < 1/200s)",
            "Stable footing / level horizon",
        ]
    )

    // MARK: - Page 30

    static let blurMovingSubjects = Recipe(
        id: "blur-moving-subjects",
        page: 30,
        title: "How to Blur Moving Subjects",
        blurb: "Show motion with intentional blur — daytime water and people, or night light trails from traffic.",
        whenToUse: "Daytime: blur a moving object (person, car, waterfall, waves) to show motion. Night: light trails from cars or someone waving a flashlight.",
        tags: [.motion],
        gear: [.camera, .tripod, .remote],
        dials: DialSettings(
            mode: .shutterPriority,
            aperture: "auto",
            shutter: "1/2s (day) · 20s (night)",
            iso: "low",
            notes: "Always use a tripod. Remote at night to prevent shake."
        ),
        steps: [
            "Mount the camera on a tripod. Use shutter priority.",
            "For daytime motion: start around 1/2 sec for a running person, moving car, or waterfall; try ~1/3 sec for waves retreating on a beach.",
            "Do not extend the shutter for too long or all detail will be lost — experiment to find the optimum speed.",
            "For night light trails: use shutter priority, tripod, and a remote shutter release. Around 20 seconds is common.",
            "Be prepared to take many photos and adjust shutter speed based on the results you are seeing.",
        ],
        tips: [
            "Tripod is essential for clean blur without camera shake.",
            "Remote release for night shots prevents shake from pressing the shutter.",
            "Too long a daytime exposure loses all subject detail.",
        ],
        equipmentChecklist: [
            "Camera",
            "Tripod",
            "Remote shutter release (especially at night)",
        ],
        subVariants: [
            SubVariant(
                id: "daytime-blur",
                label: "Daytime motion blur",
                description: "Blur a moving object — people, cars, waterfalls, or beach waves — during the day.",
                dials: DialSettings(
                    mode: .shutterPriority,
                    aperture: "auto",
                    shutter: "1/2s · waves ~1/3s",
                    iso: "low"
                ),
                tips: [
                    "1/2 sec works well for a running person, moving car, or waterfall.",
                    "1/3 sec is good for waves on a beach retreating toward the ocean.",
                    "Do not extend the shutter too long or all details will be lost.",
                ]
            ),
            SubVariant(
                id: "night-light-trails",
                label: "Night light trails",
                description: "Capture light trails from moving cars or someone waving a flashlight.",
                dials: DialSettings(
                    mode: .shutterPriority,
                    aperture: "auto",
                    shutter: "~20s",
                    iso: "low"
                ),
                tips: [
                    "20 seconds is common for catching light trails.",
                    "Use a remote shutter release to prevent camera shake.",
                    "Take many frames and adjust shutter based on results.",
                ]
            ),
        ]
    )

    // MARK: - Page 32

    static let panningSharpSubject = Recipe(
        id: "panning-sharp-subject",
        page: 32,
        title: "Keep a Moving Subject Sharp, With Motion Blur in the Background",
        blurb: "Pan with your subject so they stay sharp while the background streaks — best tried in daylight.",
        whenToUse: "Any moving subject you want sharp against a blurred background that shows motion. Best during daylight.",
        tags: [.motion],
        gear: [.camera, .flash],
        dials: DialSettings(
            mode: .shutterPriority,
            aperture: "auto",
            shutter: "1/30s (start)",
            iso: "as needed",
            notes: "Rotate your body at the same speed as the subject."
        ),
        steps: [
            "Use shutter priority with a shutter speed of 1/30 sec as a starting point.",
            "Hold the camera in your hands and rotate your body at the same speed as the moving subject. Experiment with faster or slower shutter speeds. Review and make adjustments based on the results you are seeing.",
        ],
        tips: [
            "Start at 1/30s, then experiment faster/slower.",
            "Match your body rotation to the subject’s speed.",
            "Works best in daylight.",
        ],
        equipmentChecklist: [
            "Camera (hand-held for standard technique)",
            "Flash (for advanced rear-curtain method)",
            "Subject close enough for flash (advanced)",
        ],
        subVariants: [
            SubVariant(
                id: "panning-basic",
                label: "Basic panning",
                description: "Shutter priority daylight panning — subject sharp, background blurred.",
                dials: DialSettings(
                    mode: .shutterPriority,
                    aperture: "auto",
                    shutter: "1/30s"
                ),
                tips: [
                    "Start at 1/30 sec.",
                    "Rotate with the subject; review and adjust.",
                ]
            ),
            SubVariant(
                id: "panning-advanced-flash",
                label: "Advanced + rear curtain flash",
                description: "Manual mode, high f-stop, ~1/3s, flash with rear curtain sync for close subjects.",
                dials: DialSettings(
                    mode: .manual,
                    aperture: "high f-stop",
                    shutter: "1/3s",
                    notes: "Slightly dark exposure + on-camera flash, rear curtain sync."
                ),
                tips: [
                    "Darken with a high f-stop; image should look slightly dark.",
                    "Subject must be close to the flash.",
                    "Use rear curtain sync if available.",
                ]
            ),
        ],
        advancedTip: "Use manual mode and darken the scene with a high f-stop value. Try a shutter speed of 1/3 sec. The image should look slightly dark. Use a flash on the camera — this only works if the subject is close to the flash. Try the rear curtain sync flash setting if your camera has it."
    )

    // MARK: - Page 40

    static let getDownLow = Recipe(
        id: "get-down-low",
        page: 40,
        title: "Shake Up Your Perspective by Getting Down Low",
        blurb: "Shoot at knee-height with a wide angle so the foreground dominates — the wide-angle lens paradox.",
        whenToUse: "Whenever you always shoot at head-height and want a fresh composition. Think of what the scene would look like if you were the size of a small dog.",
        tags: [.composition],
        gear: [.camera, .phone, .wideAngle],
        dials: DialSettings(
            mode: .auto,
            aperture: "any",
            shutter: "any",
            notes: "Widest angle; composition over exposure settings."
        ),
        steps: [
            "Take a photo the usual way while standing. Assess the composition and move as necessary.",
            "Kneel down low and take the same photo at knee-height. Now compare both photos. Which one is better?",
        ],
        tips: [
            "Set the lens to its widest angle.",
            "Foreground becomes the main subject; background appears smaller.",
            "Phone tip: flip the phone upside down so the lens is on the bottom to get super low.",
        ],
        equipmentChecklist: [
            "Camera or phone",
            "Wide-angle lens (or phone ultra-wide)",
            "Willingness to kneel / get dirty",
        ],
        phoneTip: "If you are shooting with a phone, you can get super low by flipping your phone upside down, so the lens is on the bottom."
    )

    // MARK: - Page 44

    static let hdrBrightsDarks = Recipe(
        id: "hdr-brights-darks",
        page: 44,
        title: "Capture all the Brights and Darks With HDR",
        blurb: "High dynamic range for scenes with bright highlights and dark shadows — keep the result looking natural.",
        whenToUse: "Scenes with bright highlights and dark shadows — especially sunsets where you need to see a dark foreground. Process without an “HDR look.”",
        tags: [.hdr],
        gear: [.camera, .phone, .tripod, .flash],
        dials: DialSettings(
            mode: .aperturePriority,
            aperture: "locked (A/Av)",
            shutter: "bracketed",
            evBracket: "−2 / 0 / +2 EV",
            notes: "Tripod required. Combine in post; keep it natural."
        ),
        steps: [
            "Decide phone vs camera method (see tips below).",
            "Use a tripod so nothing moves between frames.",
            "Digital camera: turn on bracketing for three photos at −2 EV, 0 EV, and +2 EV. Use aperture priority.",
            "Check the histogram: on the brightest image the darks should be visible; on the darkest image highlights should not be blown out. Adjust with the EV button if needed.",
            "Combine the three images into one HDR photo in post. Don’t overprocess it — keep it looking natural.",
        ],
        tips: [
            "Phone: use the built-in HDR setting; keep the phone on a tripod.",
            "Camera: bracket −2 / 0 / +2 EV in aperture priority.",
            "Verify histograms on the brightest and darkest frames.",
            "Avoid the overcooked “HDR look.”",
        ],
        equipmentChecklist: [
            "Camera or phone",
            "Tripod",
            "Post-processing app/software for merging brackets",
        ],
        subVariants: [
            SubVariant(
                id: "hdr-phone",
                label: "Cell phone method",
                description: "Use the phone’s HDR setting with a tripod for a quick multi-shot merge.",
                dials: DialSettings(
                    mode: .phoneHdr,
                    shutter: "burst (auto)",
                    notes: "Tripod so the phone does not move."
                ),
                tips: [
                    "Enable HDR in the camera app.",
                    "Keep the phone still on a tripod during the burst.",
                ]
            ),
            SubVariant(
                id: "hdr-camera",
                label: "Digital camera method",
                description: "Tripod + exposure bracketing −2/0/+2 EV in aperture priority, merge in post.",
                dials: DialSettings(
                    mode: .aperturePriority,
                    aperture: "fixed across brackets",
                    evBracket: "−2 / 0 / +2 EV",
                    notes: "Check histograms; merge naturally in post."
                ),
                tips: [
                    "Three frames: −2, 0, +2 EV.",
                    "Brightest frame: darks visible. Darkest frame: highlights not blown.",
                    "Don’t overprocess the merge.",
                ]
            ),
        ],
        phoneTip: "Most phone cameras have an HDR setting in the camera app that will fire off a few photos very quickly. Use a tripod so your phone doesn’t move while the shots are being taken."
    )

    // MARK: - Page 42 (later book pages; steps stop where the photographed page stops)

    static let panoramaFitAll = Recipe(
        id: "panorama-fit-all",
        page: 42,
        title: "Create a Panorama and Fit It All In",
        blurb: "Cover a scene that will not fit in one frame by shooting a matched set of overlapping frames. ProTune does not stitch them.",
        whenToUse: "A wide landscape, skyline, or interior that is larger than a single photo, when you want one high-resolution wide image or a print.",
        tags: [.composition],
        gear: [.camera, .phone, .tripod],
        dials: DialSettings(
            mode: .manual,
            notes: "Lock focus and exposure before the first frame. Wide lens. Start at the left."
        ),
        steps: [
            "Put the camera on a tripod in vertical orientation. Lock manual focus, shutter, and ISO so those settings stay put from the first frame to the last.",
            "Begin at the left edge with a wide-angle lens. Leave sky above the scene and foreground below it.",
        ],
        tips: [
            "A tripod keeps the overlap even. Handheld pans work, but the frames drift more easily.",
            "The phone’s built-in Camera app can shoot a panorama. ProTune captures the locked frames; it does not stitch them.",
            "This page stops after the first two steps. Later steps from the book are not included here.",
        ],
        equipmentChecklist: [
            "Camera or phone",
            "Tripod",
            "Wide-angle lens, or the phone’s widest camera",
        ],
        phoneTip: "Apply locks focus on the widest rear lens and holds the current shutter and ISO when the phone allows it. Stitch the frames in another app."
    )

    // MARK: - Page 46

    static let smoothWaterReflections = Recipe(
        id: "smooth-water-reflections",
        page: 46,
        title: "Smooth Out Water to Create Amazing Reflections",
        blurb: "A long exposure calms rippled water so the scene above it can reflect more cleanly.",
        whenToUse: "Lakes, harbors, and wet foregrounds with a strong subject above the water, especially when the surface is moving.",
        tags: [.motion],
        gear: [.camera, .tripod, .remote],
        dials: DialSettings(
            mode: .shutterPriority,
            shutter: DialSettings.longestShutter,
            iso: "low",
            notes: "Tripod and a remote release. The book uses about 3 seconds; a phone stops sooner. ND filter in daylight. Blue hour is easier."
        ),
        steps: [
            "Find the composition, then mount the camera on a tripod.",
            "Use shutter priority and a remote release so the press does not shake the camera. In daylight a neutral-density filter is what makes a multi-second shutter possible. After sunset, during the second half of blue hour, the long shutter is easier to reach.",
            "Take a frame, check that the water went smooth, and read the histogram for exposure.",
        ],
        tips: [
            "The example on this page used a 3-second shutter. An iPhone usually stops at about 1 second, which softens ripples but will not flatten choppy water.",
            "Flat water holds a reflection; ripples break it. Pick a calm moment.",
        ],
        equipmentChecklist: [
            "Camera",
            "Tripod",
            "Remote shutter release",
            "Neutral-density filter for daylight",
        ],
        phoneTip: "Sets the longest shutter this iPhone allows at low ISO. Use a tripod. In daylight the shutter gets faster so the photo is not white, and the finder says so."
    )

    // MARK: - Page 48

    static let motionBlurWater = Recipe(
        id: "motion-blur-water",
        page: 48,
        title: "Motion Blur of Moving Water",
        blurb: "Slow the shutter so a waterfall or stream turns soft, while the rocks and banks stay sharp.",
        whenToUse: "Moving water you want to look calm. Too long a shutter washes the water into a blank streak and the motion disappears.",
        tags: [.motion],
        gear: [.camera, .phone, .tripod],
        dials: DialSettings(
            mode: .shutterPriority,
            shutter: "1/4s",
            iso: "low",
            notes: "Tripod. Lowest ISO. Start at 1/4s; 1/2s is the slower end. ND filter if the scene is bright."
        ),
        steps: [
            "Compose the water, mount the camera on a tripod, and use the lowest ISO.",
            "Set shutter priority near 1/4 second, or as slow as 1/2 second. Review the blur and stop before the water loses its shape.",
            "If the frame is too bright at that shutter, add a neutral-density filter rather than speeding the shutter back up.",
        ],
        tips: [
            "Tripod first: a slow shutter blurs the whole frame if the camera moves.",
            "1/4s to 1/2s is the range on this page. Longer than that can erase the texture of the water.",
            "ProTune does not record Live Photos. The slow-shutter path here is the camera recipe; a Live Photo long exposure is a separate Camera-app trick.",
        ],
        equipmentChecklist: [
            "Camera or phone",
            "Tripod",
            "Neutral-density filter when the light is bright",
        ],
        phoneTip: "Sets a 1/4s shutter at low ISO. Use a tripod. In daylight the shutter gets faster so the photo is not white; a clip-on ND filter keeps 1/4s."
    )

    // MARK: - Page 52

    static let captureLightning = Recipe(
        id: "capture-lightning",
        page: 52,
        title: "Capture the Power of Lightning",
        blurb: "A long exposure from shelter can catch a strike. Stay out of the storm.",
        whenToUse: "A lightning storm you can watch from a safe sheltered location, with a tripod and a clear view of the sky.",
        tags: [.motion],
        gear: [.camera, .tripod],
        dials: DialSettings(
            mode: .manual,
            shutter: DialSettings.longestShutter,
            iso: "low",
            notes: "Shoot from a safe sheltered location. Tripod. The book uses about 5 seconds; a phone stops sooner, so take many frames."
        ),
        steps: [
            "Shoot from a safe sheltered location. Do not stand outside in the storm.",
            "Pick a foreground shape, mount the camera on a tripod, and aim where the last strike appeared.",
            "Use manual exposure near 5 seconds on a camera. On this phone, Apply sets the longest shutter it allows. Take a test frame, check the histogram, and change ISO if the frame is too bright or too dark.",
            "Shoot as soon as the shutter closes, then shoot again. Most frames will miss; keep going until a strike lands in the exposure.",
        ],
        tips: [
            "Shoot from a safe sheltered location.",
            "The example frame on this page was a long wait. Expect many empty frames.",
            "An iPhone usually stops at about 1 second, so each frame covers less of the storm than the book’s 5 seconds. Shoot more frames.",
        ],
        equipmentChecklist: [
            "Camera",
            "Tripod",
            "A safe sheltered place to stand",
        ],
        phoneTip: "Sets the longest shutter this iPhone allows at ISO 100. Shoot from a safe sheltered location, with a tripod."
    )

    // MARK: - Page 54

    static let shootSunset = Recipe(
        id: "shoot-sunset",
        page: 54,
        title: "Shoot a Sunset",
        blurb: "Protect the sky: low ISO, a starting shutter near 1/8s, and a stop of underexposure if the histogram clips.",
        whenToUse: "Sunset or sunrise, especially the blue hour after the sun drops, when the sky is brighter than the land and auto exposure blows the highlights.",
        tags: [.hdr],
        gear: [.camera, .phone, .tripod],
        dials: DialSettings(
            mode: .aperturePriority,
            aperture: "f/8",
            shutter: "1/8s start",
            iso: "low",
            evBracket: "−1 EV if highlights clip",
            notes: "Blue hour. Low ISO. Check the histogram. A graduated ND is optional."
        ),
        steps: [
            "Arrive early. The most even light is often the blue hour, after the sun is below the horizon. A tripod and a graduated neutral-density filter help, and neither is required.",
            "Use a low ISO and aperture priority near f/8. Start the shutter around 1/8 second and let it change as the light falls.",
            "Take a frame and read the histogram. If the highlights are clipped, drop exposure by 1 EV and shoot again.",
        ],
        tips: [
            "Do not blow out the highlights. Shadow detail is easier to lift later than a white sky.",
            "f/8 is guidance on a phone — the lens aperture is fixed.",
            "This is the book’s exposure recipe. Golden Hour & Sunset is the separate color preset that locks warm white balance.",
        ],
        equipmentChecklist: [
            "Camera or phone",
            "Tripod (helpful, not required)",
            "Graduated neutral-density filter (optional)",
        ],
        phoneTip: "Sets −1.0 EV to hold sky highlights. Aperture stays fixed; f/8 and the 1/8s start are guidance. Check the histogram after the shot."
    )

    // MARK: - Selfie pack (front camera, iOS only)

    private static let selfieDials = DialSettings(
        mode: .auto,
        notes: "Front camera. Exposure bias, flash and focus are set with the look; the still gets a light + texture pass."
    )

    static let selfieNaturalLight = Recipe(
        id: "selfie-natural-light",
        page: 0, // not from the book — page label hidden
        title: "Selfie: Natural Light",
        blurb: "Window-light selfie: exposure weighted to your face, a little warmth and softer light under the eyes.",
        whenToUse: "Daylight selfies near a window or in open shade, when you want it to look like you on a good-light day.",
        tags: [.composition],
        gear: [.phone],
        dials: selfieDials,
        steps: [
            "Face a window or open sky so the light falls on your face, not behind you.",
            "Hold the phone at or slightly above eye level, arm relaxed.",
            "The look meters on your face and lifts exposure +0.3 EV.",
            "Look at the lens, not the screen, and take a few frames.",
        ],
        tips: [
            "Soft, broad light does more than any retouch.",
            "Skin texture is kept — this is light, not a filter.",
        ],
        equipmentChecklist: ["Phone (front camera)"],
        phoneTip: "Applies the Natural Light look: face-weighted exposure, gentle under-eye light, crisp eyes."
    )

    static let selfieSoftGlow = Recipe(
        id: "selfie-soft-glow",
        page: 0, // not from the book — page label hidden
        title: "Selfie: Soft Glow",
        blurb: "A brighter key with a soft highlight glow on skin, like light bouncing back off a white wall.",
        whenToUse: "Indoor or evening selfies where you want a lifted, luminous feel.",
        tags: [.composition],
        gear: [.phone, .flash],
        dials: selfieDials,
        steps: [
            "Turn toward the brightest light source in the room.",
            "The look sets +0.5 EV and front flash to auto when your phone has it.",
            "Keep a little distance — arm's length softens the light on your face.",
        ],
        tips: [
            "Glow sits on skin highlights only; eyes and hair stay crisp.",
            "Lower the look intensity for a subtler glow.",
        ],
        equipmentChecklist: ["Phone (front camera)"],
        phoneTip: "Applies the Soft Glow look: +0.5 EV, front flash auto when supported, soft highlight bloom."
    )

    static let selfieStudioCrisp = Recipe(
        id: "selfie-studio-crisp",
        page: 0, // not from the book — page label hidden
        title: "Selfie: Studio Crisp",
        blurb: "Clean, even light with white balance held steady, crisp eyes and hair, and a quieter background.",
        whenToUse: "Profile photos and headshots against a plain or busy background.",
        tags: [.depthOfField],
        gear: [.phone],
        dials: selfieDials,
        steps: [
            "Stand facing even light with some distance from the wall behind you.",
            "The look sets +0.2 EV, then holds white balance once exposure settles.",
            "Keep your shoulders square and chin slightly forward.",
        ],
        tips: [
            "Sharpening only touches eyes, brows, lips and hair — never skin.",
            "The background softens a little; move away from it for more separation.",
        ],
        equipmentChecklist: ["Phone (front camera)"],
        phoneTip: "Applies the Studio Crisp look: WB hold after AE, feature-only sharpening, light background blur."
    )

    static let selfieLowLight = Recipe(
        id: "selfie-low-light",
        page: 0, // not from the book — page label hidden
        title: "Selfie: Low Light",
        blurb: "Dim-room selfies with front flash when your phone has it, calmer noise and gentle texture.",
        whenToUse: "Restaurants, evenings and dim interiors where the front camera gets noisy.",
        tags: [.hdr],
        gear: [.phone, .flash],
        dials: selfieDials,
        steps: [
            "Find the nearest light (a lamp, a screen, a window) and face it.",
            "The look turns on low-light boost where supported and front flash when available.",
            "Brace your elbow against your body and hold still for the shot.",
        ],
        tips: [
            "Noise is reduced before any smoothing so skin keeps its texture.",
            "If there's no front flash on your phone, any nearby light helps more than exposure.",
        ],
        equipmentChecklist: ["Phone (front camera)"],
        phoneTip: "Applies the Low Light look: +0.3 EV, low-light boost and front flash when supported, noise reduction."
    )

    static let selfiePortraitBlur = Recipe(
        id: "selfie-portrait-blur",
        page: 0, // not from the book — page label hidden
        title: "Selfie: Portrait Blur",
        blurb: "Portrait light with the background softened so your face carries the frame.",
        whenToUse: "Selfies with a distracting background when portrait mode isn't handy.",
        tags: [.depthOfField],
        gear: [.phone],
        dials: DialSettings(
            mode: .auto,
            aperture: "f/2.0 (guidance)",
            notes: "Front camera. The lens is fixed — the background blur is added to the still from a person mask."
        ),
        steps: [
            "Put a few meters between you and the background.",
            "The look meters on your face and lifts exposure +0.3 EV.",
            "Keep hair edges against a simple background for the cleanest separation.",
        ],
        tips: [
            "More distance to the background = more natural-looking blur.",
            "Lower the look intensity for a lighter blur.",
        ],
        equipmentChecklist: ["Phone (front camera)"],
        phoneTip: "Applies the Portrait Blur look: face-weighted exposure and a masked background blur on the still."
    )

    // MARK: - Everyday pack (rear camera, iOS only)

    static let everydayGoldenHour = Recipe(
        id: "everyday-golden-hour",
        page: 0,
        title: "Golden Hour & Sunset",
        blurb: "Hold the warm sunset color: lock white balance near 6000K and underexpose so the sky keeps its highlights.",
        whenToUse: "Sunsets, golden hour streets, and backlit scenes where auto white balance would wash the warmth out of the sky.",
        tags: [.hdr],
        gear: [.phone],
        dials: DialSettings(
            mode: .auto,
            evBracket: "−0.7 to −1.3 EV",
            notes: "Lock WB ~6000K. Underexpose to protect sky highlights."
        ),
        steps: [
            "Frame the sun or the brightest sky at the edge of the frame, not dead center.",
            "Apply this preset: white balance locks near 6000K so auto-WB cannot neutralize the sunset.",
            "Exposure bias sits around −1.0 EV (−0.7 to −1.3) to hold highlight detail in the sky.",
            "Tap the darker foreground if you need it lifted after the sky is safe.",
        ],
        tips: [
            "Auto white balance treats sunset orange as a cast and cools it away — lock WB instead.",
            "A little underexposure keeps color in the clouds; lift shadows later if needed.",
        ],
        equipmentChecklist: ["Phone (rear camera)"],
        phoneTip: "Applies −1.0 EV, 6000K WB lock, Golden Hour look, and a little more color."
    )

    static let everydayFoodCafe = Recipe(
        id: "everyday-food-cafe",
        page: 0,
        title: "Food & Café",
        blurb: "A slight exposure lift, white balance matched to the room, and a warm look with a little more color.",
        whenToUse: "Restaurant tables, coffee, and plated food where you want the dish to look warm and appetizing.",
        tags: [.composition],
        gear: [.phone],
        dials: DialSettings(
            mode: .auto,
            evBracket: "+0.3 EV",
            notes: "Auto WB, then held. Warm Glow adds the warmth, with a little more color and brightness."
        ),
        steps: [
            "Shoot from a 45° angle or overhead — pick one and keep the plate filling the frame.",
            "Apply this preset: +0.3 EV, Warm Glow, a light color lift, and white balance held once it matches the room.",
            "Move window light across the plate rather than mixing it with overhead café spots.",
        ],
        tips: [
            "White balance follows the light on the table, so lamps do not turn the plate orange. Moved to another table? Apply again.",
            "The color lift stays small so greens in garnish do not turn neon.",
        ],
        equipmentChecklist: ["Phone (rear camera)"],
        phoneTip: "Applies +0.3 EV, auto WB held after exposure settles, Warm Glow, and a light color and brightness lift."
    )

    static let everydayPetsKids = Recipe(
        id: "everyday-pets-kids",
        page: 0,
        title: "Pets & Kids (Freeze Action)",
        blurb: "Keeps the shutter at 1/250s or faster so playing kids and pets stay sharp, indoors or out.",
        whenToUse: "Any moving subject you want frozen — pets, kids, playgrounds, living rooms.",
        tags: [.motion],
        gear: [.phone],
        dials: DialSettings(
            mode: .shutterPriority,
            shutter: "1/250s+",
            notes: "1/250s or faster indoors. Daylight usually gives 1/500s or faster."
        ),
        steps: [
            "Apply this preset: the shutter stays at 1/250s or faster so motion stays sharp.",
            "Get down to the subject's eye level and leave space in the direction they are moving.",
            "Burst a few frames; pick the one with open eyes and sharp fur or hair.",
        ],
        tips: [
            "Indoors, 1/250s raises ISO — that is the trade for a sharp subject. A full sprint needs 1/500s, so shoot it in daylight.",
            "In a dim room the camera slows the shutter rather than take a dark photo, and tells you.",
            "Continuous focus helps when the subject runs toward you.",
        ],
        equipmentChecklist: ["Phone (rear camera)"],
        phoneTip: "Holds the shutter at 1/250s or faster with continuous focus, metering on a face when one is in frame."
    )

    static let everydayMacroDetail = Recipe(
        id: "everyday-macro-detail",
        page: 0,
        title: "Macro & Close-Up",
        blurb: "Picks the lens that focuses closest and keeps the shutter fast enough to counter hand shake.",
        whenToUse: "Flowers, food texture, products, and any subject you fill the frame with from a few inches away.",
        tags: [.depthOfField],
        gear: [.phone],
        dials: DialSettings(
            mode: .auto,
            shutter: "1/125s+",
            notes: "Closest-focusing lens at 2×. 1/125s or faster against hand shake."
        ),
        steps: [
            "Apply this preset: the closest-focusing lens at 2×, continuous focus, and a shutter of 1/125s or faster.",
            "Move in until the subject fills the frame; if the lens hunts, back off a little and try again.",
            "Brace your elbows. At close range, small shake is magnified.",
        ],
        tips: [
            "Tap the nearest important detail — a stamen, a crumb, a logo — to set the focus plane.",
            "Side light shows texture better than on-camera flash.",
            "On phones whose ultrawide cannot focus up close, the recipe stays on the 1× lens and tells you how far to stay back.",
        ],
        equipmentChecklist: ["Phone (rear camera)"],
        phoneTip: "Uses the ultrawide at 2× when it can focus up close, or the 1× lens at 2× from further back. Shutter 1/125s or faster, continuous focus."
    )

    static let everydayArchitecture = Recipe(
        id: "everyday-architecture",
        page: 0,
        title: "Architecture & Interiors",
        blurb: "1× / ultrawide framing with the thirds grid, window highlight protection, and white balance matched to the room.",
        whenToUse: "Buildings, rooms, and interiors where verticals and window light matter more than mood grades.",
        tags: [.composition],
        gear: [.phone, .wideAngle],
        dials: DialSettings(
            mode: .auto,
            evBracket: "−0.3 EV",
            notes: "Ultrawide or 1× with grid alignment. Auto WB, then held. Protect window highlights."
        ),
        steps: [
            "Turn on the grid. Keep verticals parallel to the frame edges; step back rather than tilting up.",
            "Apply this preset: 1× wide lens, −0.3 EV for windows, white balance held once it matches the room.",
            "If the room needs more width, pinch to 0.5× ultrawide after apply.",
        ],
        tips: [
            "Holding white balance keeps white walls the same color from frame to frame. Apply again in a room with different light.",
            "A slight underexposure holds window views; lift interior shadows later if needed.",
        ],
        equipmentChecklist: ["Phone (rear camera)", "Rule-of-thirds grid on"],
        phoneTip: "Applies 1× wide, grid on, −0.3 EV, auto WB held after exposure settles, and the Crisp Cool look."
    )

    // MARK: - Night pack (rear camera, iOS only)

    static let nightNeonStreet = Recipe(
        id: "night-neon-street",
        page: 0,
        title: "Neon & Night Street",
        blurb: "Highlight protection for signs and streetlights, punchy contrast, and stronger color.",
        whenToUse: "Night streets, neon, shop signs, and wet pavement where auto exposure blows the lights.",
        tags: [.hdr],
        gear: [.phone],
        dials: DialSettings(
            mode: .auto,
            evBracket: "−0.7 to −1.0 EV",
            notes: "Protect sign highlights. Stronger color across the whole photo."
        ),
        steps: [
            "Find a sign or storefront as the key light; keep the brightest tube from clipping.",
            "Apply this preset: −0.7 EV, low-light boost, Lo-Fi Punch, and a color boost that turns reds slightly pink.",
            "Brace against a wall or pole — night shutter speeds still need a steady hold.",
        ],
        tips: [
            "Underexposing keeps neon color; the sensor can lift shadows more easily than recover clipped tubes.",
            "ISO stays at 1600 or below when a handheld shutter allows it, so noise does not smear the color. On darker streets it rises rather than leave the photo dark.",
        ],
        equipmentChecklist: ["Phone (rear camera)"],
        phoneTip: "Applies −0.7 EV, low-light boost, ISO up to 1600 where the light allows, Lo-Fi Punch, and stronger color."
    )

    static let nightCandlelight = Recipe(
        id: "night-candlelight",
        page: 0,
        title: "Dim Restaurant & Candlelight",
        blurb: "A steady handheld shutter floor with warm white balance so candlelight stays warm, not muddy gray.",
        whenToUse: "Restaurants, dinners, and any scene lit by candles, lamps, or warm practicals.",
        tags: [.hdr],
        gear: [.phone],
        dials: DialSettings(
            mode: .auto,
            shutter: "1/30–1/60s",
            notes: "Handheld shutter floor. Warm WB preserved."
        ),
        steps: [
            "Apply this preset: WB locks warm (~3200K) so auto-WB does not gray-out the candles.",
            "The shutter stays at 1/30s or faster so handheld frames do not smear; brace your elbows.",
            "Turn faces toward the candle or lamp rather than the dark side of the table.",
        ],
        tips: [
            "Auto white balance treats candle orange as a cast — locking WB keeps the mood.",
            "If the frame is still soft, rest the phone on the table edge.",
        ],
        equipmentChecklist: ["Phone (rear camera)"],
        phoneTip: "Applies 3200K warm WB, a shutter of 1/30s or faster, ISO up to 3200, Warm Glow, and low-light boost."
    )

    static let nightLightTrails = Recipe(
        id: "night-light-trails",
        page: 0,
        title: "Night Light Trails",
        blurb: "Tripod plus the phone’s longest shutter at low ISO, for short streaks of light from night traffic.",
        whenToUse: "Night streets, bridges, and overlooks where car lights can streak across a still frame.",
        tags: [.motion],
        gear: [.phone, .tripod],
        dials: DialSettings(
            mode: .shutterPriority,
            shutter: DialSettings.longestShutter,
            iso: "low",
            notes: "Tripod required. Low ISO. A phone’s longest shutter gives short trails."
        ),
        steps: [
            "Mount the phone on a tripod or a solid ledge. Handheld will smear the whole frame.",
            "Apply this preset: the longest shutter this phone allows, ISO 200 or lower, locked WB.",
            "Press the shutter just before the cars cross the frame. Fast traffic close to you leaves the longest trails.",
        ],
        tips: [
            "An iPhone usually stops at about 1 second. For longer trails, take several frames and blend them in another app.",
            "On a brightly lit street the shutter gets faster so the photo is not white. Pick a darker spot or use an ND filter.",
            "Use the volume button or a timer so the press does not shake the phone.",
        ],
        equipmentChecklist: ["Phone (rear camera)", "Tripod"],
        phoneTip: "Applies the longest shutter this iPhone allows, ISO 200 or lower, and a 4000K WB lock. Use a tripod."
    )

    // MARK: - Color looks pack (iOS only)

    static let lookStreetBW = Recipe(
        id: "look-street-bw",
        page: 0,
        title: "High-Contrast Street B&W",
        blurb: "Monochrome look, fast shutter, and deep shadows for graphic street frames.",
        whenToUse: "Street scenes, silhouettes, and harsh sun where color would distract from shape and contrast.",
        tags: [.composition],
        gear: [.phone],
        dials: DialSettings(
            mode: .shutterPriority,
            shutter: "1/250s+",
            evBracket: "−0.3 EV",
            notes: "Monochrome look. Fast shutter. Deep shadows."
        ),
        steps: [
            "Look for shapes, shadows, and gesture rather than color.",
            "Apply this preset: black and white with Mono Ink contrast, shutter 1/250s or faster, −0.3 EV for deeper blacks.",
            "Place the subject against a bright wall or open sky so the silhouette reads.",
        ],
        tips: [
            "High contrast B&W wants a fast shutter so edges stay crisp. After dark, ISO rises to hold it.",
            "Watch the histogram: deep shadows are the point, clipped faces are not. For harder blacks, raise Mono Ink.",
        ],
        equipmentChecklist: ["Phone (rear camera)"],
        phoneTip: "Applies black and white with no color left, Mono Ink at 30% for contrast, a shutter of 1/250s or faster, and −0.3 EV."
    )

    static let lookMoodyOvercast = Recipe(
        id: "look-moody-overcast",
        page: 0,
        title: "Moody Overcast & Rain",
        blurb: "Slight underexposure, cool white balance, and muted color for gray days.",
        whenToUse: "Overcast days, rain, wet streets, and fog where a cheerful grade would fight the weather.",
        tags: [.hdr],
        gear: [.phone],
        dials: DialSettings(
            mode: .auto,
            evBracket: "−0.5 EV",
            notes: "Cool WB (5000K). Muted color across the whole photo."
        ),
        steps: [
            "Apply this preset: −0.5 EV, white balance locked at 5000K so gray light turns cool, Moody Film, and muted color.",
            "Include sky or wet ground so the cool grade has something to sit on.",
            "Keep the horizon level; overcast scenes show tilt immediately.",
        ],
        tips: [
            "Muted color keeps foliage from looking sunny on a gray day.",
            "A half-stop under holds cloud texture.",
        ],
        equipmentChecklist: ["Phone (rear camera)"],
        phoneTip: "Applies −0.5 EV, cool 5000K WB, Moody Film, and muted color."
    )

    static let lookWarmFilm = Recipe(
        id: "look-warm-film",
        page: 0,
        title: "Warm Film Daylight",
        blurb: "Warm white balance, light grain, and a small hue shift for daylight film color.",
        whenToUse: "Daylight walks, parks, and portraits in open shade when you want a film-like warmth.",
        tags: [.composition],
        gear: [.phone],
        dials: DialSettings(
            mode: .auto,
            notes: "Warm WB (6000K). Film Grain. Small hue shift across the whole photo."
        ),
        steps: [
            "Apply this preset: 6000K warm WB, Film Grain look, and a small hue shift.",
            "Shoot with the sun behind or beside you so the warm grade has real light to work with.",
            "Keep skies and white shirts below clipping; the look cannot bring back blown highlights.",
        ],
        tips: [
            "Film Grain adds texture; lower the look intensity if the grain feels heavy.",
            "The hue shift moves every color a little: reds lean orange and yellows lean green.",
        ],
        equipmentChecklist: ["Phone (rear camera)"],
        phoneTip: "Applies warm 6000K WB, Film Grain, and a small hue shift across the whole photo."
    )

    // MARK: - Video pack (iOS only)

    static let videoCinematic = Recipe(
        id: "video-cinematic",
        page: 0,
        title: "Cinematic Video",
        blurb: "Switch to video, lock white balance and exposure, and hold a 180° shutter for smooth motion.",
        whenToUse: "Narrative clips, B-roll, and any shot where flicker from auto-WB or auto-exposure would show.",
        tags: [.motion],
        gear: [.phone],
        dials: DialSettings(
            mode: .manual,
            shutter: "1/48s",
            notes: "Video mode. 24 fps. 180° shutter. Lock WB and exposure."
        ),
        steps: [
            "Apply this preset: camera switches to Video, 24 fps, 1/48s shutter (180° rule).",
            "White balance holds after exposure settles so the clip does not drift.",
            "Move slowly. The 180° shutter keeps motion blur natural.",
            "In daylight 1/48s is too bright for a phone lens, so the shutter goes faster and the finder says so. A clip-on ND filter keeps 1/48s.",
        ],
        tips: [
            "Locking WB and exposure stops the 'breathing' you see when auto rides through a pan.",
            "If 24 fps is unavailable, the camera clamps to the nearest supported rate.",
        ],
        equipmentChecklist: ["Phone (rear camera)"],
        phoneTip: "Switches to Video, 24 fps, 1/48s shutter (faster in bright light), Blockbuster look, WB hold after AE."
    )

    static let videoConcertStage = Recipe(
        id: "video-concert-stage",
        page: 0,
        title: "Concert & Stage Video",
        blurb: "Highlight protection and locked white balance so colored stage LEDs do not confuse auto-WB.",
        whenToUse: "Concerts, theater, clubs, and any stage lit by saturated LEDs or follow spots.",
        tags: [.hdr],
        gear: [.phone],
        dials: DialSettings(
            mode: .auto,
            evBracket: "−1.0 EV",
            notes: "Video mode. −1.0 EV. Lock WB so stage LEDs do not drive auto-WB."
        ),
        steps: [
            "Apply this preset: Video mode, −1.0 EV, WB hold after AE, 30 fps.",
            "Expose for the performer's face or the brightest LED, not the dark crowd.",
            "Hold still or brace on a rail — concert light is contrasty and shake shows.",
        ],
        tips: [
            "Auto-WB chases magenta and blue stage lights and pumps the whole clip.",
            "−1.0 EV keeps LED color instead of a white blob.",
        ],
        equipmentChecklist: ["Phone (rear camera)"],
        phoneTip: "Switches to Video, −1.0 EV, WB hold, Lo-Fi Punch look."
    )

    static let videoTalkingHead = Recipe(
        id: "video-talking-head",
        page: 0,
        title: "Talking Head & Vlog",
        blurb: "Face-weighted exposure with locked white balance so skin tones stay steady while you talk.",
        whenToUse: "Vlogs, talking-head clips, and interviews on the front or rear camera.",
        tags: [.composition],
        gear: [.phone],
        dials: DialSettings(
            mode: .auto,
            notes: "Video mode. Face-weighted exposure. Lock WB for steady skin tones."
        ),
        steps: [
            "Apply this preset: Video mode, face metering when a face is detected, WB hold after AE.",
            "Face a window or soft key light; avoid mixed overhead spots.",
            "Keep the lens at eye level and leave a little headroom.",
        ],
        tips: [
            "Locked WB stops skin from shifting when you turn toward a different wall color.",
            "This preset stays on the current camera so front-camera vlogs still work.",
        ],
        equipmentChecklist: ["Phone"],
        phoneTip: "Switches to Video, meters on the face, holds WB, light Warm Glow."
    )
}
