import Foundation
import Combine
import os
import os.log
import UIKit

// MARK: - os_signpost latency instrumentation (tap → applied)
//
// PENDING device numbers: measure in Instruments with the os_signpost
// instrument on the "AutoOptimize" category. The interval
// `auto_optimize` spans from the Auto Optimize tap (`begin`) to the moment
// the controller reaches Ready or Error (`end`, with the outcome attached).
// The wall-clock tap→ready number is ALSO attached to the
// `auto_optimize_success` analytics event as `latency_ms` so it can be read
// from telemetry without a device in hand.

enum AOPerf {
    private static let log = OSLog(subsystem: "com.ragnus.mvp", category: "AutoOptimize")

    /// Begin the tap→applied interval. Returns an opaque id for `end(_:outcome:)`.
    static func begin(runId: String) -> OSSignpostID {
        let id = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: "auto_optimize", signpostID: id,
                    "tap-to-applied run %{public}s", runId)
        return id
    }

    static func end(_ id: OSSignpostID, outcome: String) {
        os_signpost(.end, log: log, name: "auto_optimize", signpostID: id,
                    "outcome %{public}s", outcome)
    }

    /// Per-analysis frame-stats timing (Phase 2). `gpuMs` comes from the
    /// command buffer's `gpuStartTime`/`gpuEndTime`; nil on the CPU fallback
    /// or when the device reports no timestamps. `wallMs` is the end-to-end
    /// `analyze` time. Target <2 ms GPU time on A15 — **device measurement
    /// pending** (no GPU on the build VM; CI macOS runners have no usable
    /// GPU either, so the Metal path is exercised on-device only).
    static func recordFrameStats(wallMs: Double, gpuMs: Double?, source: String) {
        let gpuStr = gpuMs.map { String(format: "%.3f", $0) } ?? "n/a"
        os_signpost(.event, log: log, name: "gpu_frame_stats",
                    "wall_ms %f gpu_ms %{public}s source %{public}s",
                    wallMs, gpuStr, source)
    }
}

@MainActor
final class AutoOptimizeController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case sensing(String)
        case reasoning(String)
        case applying(String)
        case verifying(String)
        case ready
        case error(String)

        var isRunning: Bool {
            switch self {
            case .sensing, .reasoning, .applying, .verifying: true
            case .idle, .ready, .error: false
            }
        }

        var statusCopy: String {
            switch self {
            case .idle: return "Auto Optimize"
            case .sensing(let s): return s
            case .reasoning(let s): return s
            case .applying(let s): return s
            case .verifying(let s): return s
            case .ready: return "Ready"
            case .error(let msg): return msg
            }
        }
    }

    @Published var phase: Phase = .idle
    @Published var beforeSnapshot: SettingsSnapshot?
    @Published var afterSnapshot: SettingsSnapshot?
    @Published var diffs: [DiffLine] = []
    @Published var advancedDiffs: [DiffLine] = []
    @Published var reasonNote: String?
    @Published var tips: [String] = []
    @Published var chosenRecipeId: String?
    @Published var chosenRecipeTitle: String?
    @Published var verifyWarning: String?
    @Published var agentBaseline: SettingsSnapshot?
    @Published var isDirtyOverride = false
    @Published var teachWhy: String?
    @Published var coachOnly: CoachOnly?
    @Published var panCue: PanCue?
    @Published var senseSummary: String?
    /// Suggested look from Auto Optimize — never silent apply (Apply / Dismiss chip).
    @Published var suggestedLook: CreativeLook?
    /// Bumps when Pass 1 / Pass 2 successfully writes dials — CameraView shows on-finder apply burst.
    @Published var applyFeedbackToken: Int = 0
    /// Look id auto-applied by the last run (for look_undone telemetry).
    @Published var autoAppliedLookId: String?
    /// HSL grade Auto Optimize wrote this run. Reset-to-agent restores it.
    @Published var agentColorGrade: ColorGrade = .identity
    /// Dials Auto Optimize wrote this run. Reset-to-agent writes them again.
    private var agentTargets: PhoneTargets?
    /// Set when selfie-aware AO applied a selfie look this run (front camera + face) —
    /// CameraView plays the transient selfie feedback once per run id.
    @Published var selfieAutoApplied: SelfieAutoApplied?
    /// Runner-up chip: one-tap switch when the top recipe is uncertain.
    @Published var alsoTryRecipeId: String?
    @Published var alsoTryRecipeTitle: String?
    @Published var alsoTryProbability: Double?
    /// Set when the scene materially changed after Ready — UI shows
    /// "Scene changed — re-optimize?". Never triggers a silent re-run.
    @Published var sceneChangedSuggestion: String?
    /// Monotonic id of the last run (ties outcome telemetry to the run).
    /// Consumed by capture and cleared when the 30 s capture window closes.
    private(set) var lastRunId: String?
    /// Run id that survives capture / capture-window close so Also-try taps
    /// can still join to the success that offered the chip.
    private(set) var telemetryRunId: String?
    /// When the last run finished — photo-captured outcomes count within 30 s.
    private(set) var lastRunDate: Date?

    /// Run id for outcome joins that must outlive the capture window.
    var joinableRunId: String? { telemetryRunId ?? lastRunId }
    /// Trigger of the last run: manual / auto_first_capture / subject_change / voice / deep_link / teach.
    private(set) var lastTrigger: String = "manual"
    /// Run id for which a manual dial override was already tracked (one per run).
    private var overrideTrackedForRun: String?
    /// Numeric dial state at AO Ready (post-verify read-back) — the baseline
    /// for override deltas in `optimize_dial_override`.
    private var appliedDialsAtReady: AppliedDials?
    /// Run id whose dial-override label is armed but not yet recorded — the
    /// label fires at the user's capture or after dial inactivity (Section D).
    private var pendingOverrideRunId: String?
    /// 3 s dial-inactivity task for the pending override label.
    private var overrideInactivityTask: Task<Void, Never>?
    /// Weak session for the inactivity path (markDirty may be called without one).
    private weak var pendingOverrideSession: CameraSession?
    /// Test seam: override-label events go here instead of Analytics.
    var overrideLabelSink: (([String: String]) -> Void)?
    /// Test seam: dial-inactivity delay before the deferred override label fires.
    static var overrideLabelInactivityDelayNanoseconds: UInt64 = 3_000_000_000
    /// Set by the camera view while the user's own capture is in flight — the
    /// armed opt-in bracket yields to it (Section D).
    var isUserCaptureInFlight = false
    /// 30 s capture-window task: fires `optimize_capture_abandoned` when the
    /// window closes without a capture.
    private var captureWindowTask: Task<Void, Never>?

    /// True when an AO run turned the (front) flash ON — a later run whose look
    /// doesn't want it turns it back off (never touches a user-set flash).
    private var aoTurnedFlashOn = false

    /// (c) The capture session stopped (background / tab switch): an in-flight
    /// run or Pass 2 refine must not keep writing to the device across the
    /// restart.
    func handleSessionPaused() {
        cloudRefineTask?.cancel()
        cloudRefineTask = nil
        isCloudRefining = false
        if phase.isRunning { clear() }
    }

    /// "Reset camera": cancel the in-flight run (its verify loop / WB wait
    /// are fenced by `CameraSession.resetEpoch`) and Pass 2 refine, and drop
    /// everything this controller holds about the last run — status, suggested
    /// look, selfie-auto ownership, also-try — so the next run chooses afresh.
    /// Never touches the device; `CameraSession.resetToDefaults` does that.
    func handleUserReset() {
        // clear() cancels cloud refine / scene watch and bumps runGeneration —
        // the in-flight run reports auto_optimize_cancel at its next stage.
        clear()
        aoTurnedFlashOn = false
    }

    /// (c) The capture session restarted: the device was reset to continuous
    /// AE/AF, so the last run's exposure status no longer describes the finder.
    func handleSessionRestarted() {
        verifyWarning = nil
    }

    /// Set when the user undoes an Auto Optimize — never auto-run again for this install.
    static let userUndidKey = "autoOptimize.userUndid"

    private let log = Logger(subsystem: "com.ragnus.mvp", category: "AutoOptimize")

    /// Pass 2 cloud refine — Settings can disable. Default OFF (local-first).
    static let cloudRefineDefaultsKey = "autoOptimize.cloudRefineEnabled"
    /// Back-compat alias for Settings binding.
    static let deepCoachDefaultsKey = cloudRefineDefaultsKey
    static var cloudRefineEnabled: Bool {
        get {
            // Local-first: Pass 1 on-device is the happy path. Pass 2 cloud refine opt-in.
            if UserDefaults.standard.object(forKey: cloudRefineDefaultsKey) == nil { return false }
            return UserDefaults.standard.bool(forKey: cloudRefineDefaultsKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: cloudRefineDefaultsKey) }
    }
    static var deepCoachEnabled: Bool {
        get { cloudRefineEnabled }
        set { cloudRefineEnabled = newValue }
    }

    /// Shadow-deploy the Core ML recipe scorer: run it beside JSON on every
    /// Auto Optimize tap, keep serving JSON, and log both picks under `run_id`.
    /// Default ON so a bundled model starts collecting comparison telemetry
    /// without changing the recipe the user sees. Independent of the
    /// experimental "serve Core ML" toggle.
    static let shadowCoreMLDefaultsKey = "recipeScorer.shadowCoreML"
    static var shadowCoreMLEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: shadowCoreMLDefaultsKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: shadowCoreMLDefaultsKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: shadowCoreMLDefaultsKey) }
    }

    /// True when the compiled RecipeScorer model is in `bundle`. Does not
    /// load the model — a missing file is the common case until training ships.
    nonisolated static func coreMLModelBundled(in bundle: Bundle = .main) -> Bool {
        bundle.url(forResource: "RecipeScorer", withExtension: "mlmodelc") != nil
    }

    /// Pass 2 in flight — pill shows “Ready · refining…”; shutter stays enabled.
    @Published var isCloudRefining = false

    /// Monotonic run id so late Pass 2 responses cannot clobber a newer Optimize.
    private var runGeneration = 0
    private var cloudRefineTask: Task<Void, Never>?
    private var sceneWatchTask: Task<Void, Never>?
    /// Test seam: JSON scorer used as the served baseline (and always scored
    /// in shadow mode). Nil → production `JSONRecipeScorer()`.
    var jsonScorerForTests: RecipeScoring?
    /// Test seam: Core ML stand-in. When set, shadow / serve-Core-ML treat
    /// the model as available without a bundled `.mlmodelc`.
    var coreMLScorerForTests: RecipeScoring?
    /// Test seam: override bundled-model detection.
    var coreMLModelAvailableForTests: Bool?
    /// Test seam: override `ProcessInfo.thermalState == .critical`.
    var thermalCriticalForTests: Bool?
    /// Last closed-loop verify outcome, copied onto `optimize_dial_override`
    /// so a later override can be classified as exposure miss vs recipe miss.
    private var lastVerifyTelemetry: [String: String] = [:]
    /// Scene note used by the last Auto Optimize run. Camera clears the field
    /// after a manual/voice run, so capture metadata reads this snapshot.
    private(set) var lastSceneNote: String = ""
    /// `"json"` or `"coreml"` — the scorer whose pick was served.
    private(set) var lastServedScorer: String?
    private(set) var lastScorerConfidence: Double?
    private(set) var lastTopFeatures: [String] = []
    private(set) var lastTop2Margin: Double?
    /// Structured verify summary for saved-photo metadata.
    private(set) var lastVerifySnapshot: ProTuneCaptureMetadata.ExposureVerify?

    /// The scorer whose pick is served to the user. JSON unless the
    /// experimental Core ML toggle is on and the device is not thermal-critical.
    /// Shadow mode never changes this.
    private var servingScorer: RecipeScoring {
        if isThermalCritical { return jsonScorer }
        if RecipeScorerSelector.useCoreML {
            return coreMLScorerForTests ?? RecipeScorerSelector.scorer()
        }
        return jsonScorer
    }

    private var jsonScorer: RecipeScoring {
        jsonScorerForTests ?? JSONRecipeScorer()
    }

    private var isThermalCritical: Bool {
        thermalCriticalForTests ?? (ProcessInfo.processInfo.thermalState == .critical)
    }

    private var coreMLModelAvailable: Bool {
        if coreMLScorerForTests != nil { return true }
        return coreMLModelAvailableForTests ?? Self.coreMLModelBundled()
    }

    var teachOneLiner: String? {
        let tw = teachWhy?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !tw.isEmpty { return tw }
        return reasonNote
    }

    /// Status for AgentStatusPill (Ready · look suggested when chip pending).
    var pillStatus: String {
        if let verifyWarning, !verifyWarning.isEmpty { return verifyWarning }
        if case .ready = phase, isCloudRefining { return "Ready · refining…" }
        if case .ready = phase, suggestedLook != nil { return "Ready · look suggested" }
        return phase.statusCopy
    }

    var coreDiffs: [DiffLine] {
        CameraFinderReadout.meaningfulDiffs(diffs.filter { $0.tier == .core })
    }

    private let api: APIClient
    /// Fallback when subscription-status has not loaded (matches server FREE_DAILY_LIMIT default from #71).
    static let freeDailyLimit = FreeOptimizeQuota.defaultDailyLimit

    init(api: APIClient = .shared) { self.api = api }

    /// Successful-output quota (welcome window: 10 in first 24h, then daily limit).
    var quota: FreeOptimizeQuota { FreeOptimizeQuota() }

    var freeRemainingToday: Int {
        quota.remaining(serverDailyLimit: nil)
    }

    /// Local AO quota counts successful optimizes on device (local AO never hits the server,
    /// so server `asksRemaining` — the Ask/Recommend pool — is not used here).
    func freeRemainingToday(entitlements: EntitlementsStore) -> Int {
        quota.remaining(serverDailyLimit: entitlements.status.freeDailyLimit)
    }

    func canRun(isPro: Bool) -> Bool {
        isPro || freeRemainingToday > 0
    }

    /// Pro / unlimited allowlist / asksLimit == nil → unlimited. Else free successful-output pool.
    func canRun(entitlements: EntitlementsStore) -> Bool {
        if isUnlimitedAsk(entitlements) { return true }
        return freeRemainingToday(entitlements: entitlements) > 0
    }

    /// Called only on optimize success — failures, timeouts and cancels never consume.
    private func consumeSharedFreeIfNeeded(_ entitlements: EntitlementsStore) {
        quota.recordSuccess(countsAgainstFree: !isUnlimitedAsk(entitlements))
        objectWillChange.send()
    }

    /// Server Ask identity is unlimited when asksLimit is nil (Pro or allowlists from #71).
    private func isUnlimitedAsk(_ entitlements: EntitlementsStore) -> Bool {
        entitlements.isPro
            || entitlements.status.unlimited == true
            || entitlements.status.asksLimit == nil
    }

    func resetToAgent(session: CameraSession) {
        guard agentBaseline != nil else { return }
        if let id = chosenRecipeId, let recipe = BundledPresets.recipe(id: id) {
            // apply(recipe:) clears dials, look and grade first: put this run's own back after it.
            let grade = agentColorGrade
            let targets = agentTargets
            let look = session.activeLookOwner == .auto ? session.activeCreativeLook : nil
            Task {
                guard await session.apply(recipe: recipe) else { return }
                if let targets { _ = await session.applyPhoneTargets(targets) }
                if let look { session.setActiveLook(look, owner: .auto, applySelfieLight: false) }
                session.setColorGrade(grade, owner: .auto)
            }
        }
        session.setColorGrade(agentColorGrade, owner: .auto)
        afterSnapshot = agentBaseline
        isDirtyOverride = false
        phase = .ready
    }

    /// Manual dial touch after an optimize. Arms the deferred
    /// `optimize_dial_override` label — the event records the FINAL dial
    /// state at the user's capture or after 3 s of dial inactivity, whichever
    /// comes first, compared against the applied-at-Ready state. The first
    /// touch's tiny partial delta is NOT the training signal (Section D).
    func markDirty(session: CameraSession? = nil) {
        isDirtyOverride = true
        guard let runId = lastRunId, overrideTrackedForRun != runId else { return }
        if let session { pendingOverrideSession = session }
        pendingOverrideRunId = runId
        scheduleOverrideInactivityLabel()
    }

    /// Record the deferred `optimize_dial_override` label: the FINAL dial
    /// state (at capture or after 3 s of dial inactivity) vs the
    /// applied-at-Ready state. Once per run; no-ops when no override is armed
    /// or the run moved on. Called from the capture-completion path and the
    /// inactivity timer.
    func recordPendingOverrideLabel() {
        overrideInactivityTask?.cancel()
        overrideInactivityTask = nil
        guard let runId = pendingOverrideRunId, runId == lastRunId else {
            pendingOverrideRunId = nil
            return
        }
        pendingOverrideRunId = nil
        let session = pendingOverrideSession
        pendingOverrideSession = nil
        var props: [String: String] = [
            "recipe_id": chosenRecipeId ?? "",
            "trigger": lastTrigger,
            "run_id": runId,
        ]
        if let session, let applied = appliedDialsAtReady {
            let current = AppliedDials(
                shutterSec: session.exposureSeconds,
                iso: session.iso,
                ev: session.evBias,
                wbKelvin: session.currentWhiteBalanceKelvin(),
                recipeId: chosenRecipeId ?? "",
                hueDegrees: session.colorGrade.hueDegrees,
                saturation: session.colorGrade.saturation,
                luminosity: session.colorGrade.luminosity)
            // Slider touch that landed back on the Ready values (or never
            // moved a dial) is noise — do not emit +0.00 deltas, and leave
            // the run unmarked so a later real override can still label.
            if Self.isNoOpDialOverride(
                applied: applied, current: current, inAutoExposure: session.isAutoExposure) {
                return
            }
            props.merge(Self.overrideLabelProps(
                applied: applied,
                current: current,
                inAutoExposure: session.isAutoExposure)) { _, new in new }
        }
        overrideTrackedForRun = runId
        // Join the closed-loop outcome so analysis can tell an exposure miss
        // from a wrong recipe without a second lookup.
        props.merge(lastVerifyTelemetry) { current, _ in current }
        if let sink = overrideLabelSink {
            sink(props)
        } else {
            Analytics.shared.track("optimize_dial_override", props: props)
        }
    }

    /// (Re)start the 3 s dial-inactivity timer for the pending override label.
    private func scheduleOverrideInactivityLabel() {
        overrideInactivityTask?.cancel()
        overrideInactivityTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.overrideLabelInactivityDelayNanoseconds)
            guard let self, !Task.isCancelled else { return }
            self.recordPendingOverrideLabel()
        }
    }

    /// Test seam: seeds the "current run" (run id + applied-at-Ready dials)
    /// without running the pipeline.
    func seedCurrentRunForTests(runId: String, appliedDials: AppliedDials) {
        lastRunId = runId
        telemetryRunId = runId
        lastRunDate = Date()
        appliedDialsAtReady = appliedDials
        overrideTrackedForRun = nil
        pendingOverrideRunId = nil
        lastVerifyTelemetry = [:]
    }

    /// Test seam: seed verify-loop outcome copied onto the override label.
    func seedVerifyTelemetryForTests(_ props: [String: String]) {
        lastVerifyTelemetry = props
    }

    /// The single training target for ExposureOffsetNet: the total exposure
    /// change the user's override made, in stops — log2 of the (t·ISO) ratio
    /// plus the EV-bias delta. The EV delta is included only in auto
    /// exposure; in custom exposure the EV dial is a no-op. Nil on
    /// degenerate dials. Pure and nonisolated — unit-tested.
    nonisolated static func exposureDeltaStops(
        applied: AppliedDials,
        current: AppliedDials,
        inAutoExposure: Bool
    ) -> Double? {
        guard applied.shutterSec > 0, applied.iso > 0,
              current.shutterSec > 0, current.iso > 0 else { return nil }
        let ratio = (current.shutterSec * Double(current.iso))
            / (applied.shutterSec * Double(applied.iso))
        var stops = log2(ratio)
        if inAutoExposure { stops += Double(current.ev - applied.ev) }
        return stops
    }

    /// Deferred override-label props: the per-dial deltas plus the single
    /// `exposure_delta_stops` training target. Pure and nonisolated —
    /// unit-tested.
    nonisolated static func overrideLabelProps(
        applied: AppliedDials,
        current: AppliedDials,
        inAutoExposure: Bool
    ) -> [String: String] {
        var props = dialDeltaProps(applied: applied, current: current)
        if let stops = exposureDeltaStops(applied: applied, current: current, inAutoExposure: inAutoExposure) {
            props["exposure_delta_stops"] = String(format: "%+.2f", stops)
        }
        return props
    }

    /// Numeric dial state (Phase 3 outcome telemetry).
    struct AppliedDials: Equatable {
        var shutterSec: Double
        var iso: Float
        var ev: Float
        var wbKelvin: Float?
        var recipeId: String
        var hueDegrees: Double = 0
        var saturation: Double = 1
        var luminosity: Double = 0
    }

    /// Snapshot the post-verify dial state at Ready (call after read-backs refresh).
    private func captureAppliedDials(session: CameraSession, recipeId: String) {
        appliedDialsAtReady = AppliedDials(
            shutterSec: session.exposureSeconds,
            iso: session.iso,
            ev: session.evBias,
            wbKelvin: session.currentWhiteBalanceKelvin(),
            recipeId: recipeId,
            hueDegrees: session.colorGrade.hueDegrees,
            saturation: session.colorGrade.saturation,
            luminosity: session.colorGrade.luminosity)
    }

    /// Deltas between the AO-applied dials and the user's override.
    /// Pure and nonisolated — unit-tested.
    nonisolated static func dialDeltaProps(applied: AppliedDials, current: AppliedDials) -> [String: String] {
        var p: [String: String] = [:]
        p["ev_delta"] = String(format: "%+.1f", current.ev - applied.ev)
        if applied.shutterSec > 0, current.shutterSec > 0 {
            p["shutter_delta_stops"] = String(format: "%+.2f", log2(current.shutterSec / applied.shutterSec))
        }
        if applied.iso > 0, current.iso > 0 {
            p["iso_delta_stops"] = String(format: "%+.2f", log2(Double(current.iso / applied.iso)))
        }
        if let a = applied.wbKelvin, let c = current.wbKelvin, a > 0, c > 0 {
            p["wb_kelvin_delta"] = String(format: "%+.0f", c - a)
        }
        p["recipe_unchanged"] = (applied.recipeId == current.recipeId) ? "1" : "0"
        p["hue_delta"] = String(format: "%+.1f", current.hueDegrees - applied.hueDegrees)
        p["saturation_delta"] = String(format: "%+.2f", current.saturation - applied.saturation)
        p["luminosity_delta"] = String(format: "%+.2f", current.luminosity - applied.luminosity)
        return p
    }

    /// True when every recorded dial delta is a formatted zero and the recipe
    /// did not change. Matches the `+0.00` / `+0.0` / `+0` telemetry strings
    /// so a slider touch that did not move the shot is not a training label.
    nonisolated static func isNoOpDialOverride(
        applied: AppliedDials,
        current: AppliedDials,
        inAutoExposure: Bool
    ) -> Bool {
        guard applied.recipeId == current.recipeId else { return false }
        let props = overrideLabelProps(
            applied: applied, current: current, inAutoExposure: inAutoExposure)
        let keys = [
            "exposure_delta_stops", "ev_delta", "shutter_delta_stops",
            "iso_delta_stops", "wb_kelvin_delta", "hue_delta",
            "saturation_delta", "luminosity_delta",
        ]
        for key in keys {
            guard let raw = props[key] else { continue }
            let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "+"))
            guard let value = Double(trimmed) else { return false }
            if abs(value) > 0 { return false }
        }
        return true
    }

    func dismissSuggestedLook() {
        if let look = suggestedLook {
            Analytics.shared.track("look_dismissed", props: [
                "look_id": look.id,
                "source": "suggested",
                "run_id": lastRunId ?? "",
            ])
        }
        suggestedLook = nil
    }

    /// Persistent Undo: restore the pre-optimize camera (auto exposure / focus, no look / LUT).
    func undo(session: CameraSession) {
        let lookId = session.activeCreativeLook?.id
        Analytics.shared.track("optimize_undone", props: [
            "recipe_id": chosenRecipeId ?? "",
            "trigger": lastTrigger,
            "had_look": lookId == nil ? "0" : "1",
            "run_id": lastRunId ?? "",
        ])
        if let lookId, lookId == autoAppliedLookId {
            Analytics.shared.track("look_undone", props: Self.lookUndoneProps(
                lookId: lookId,
                autoApplied: true,
                source: "undo",
                runId: joinableRunId ?? lastRunId,
                recipeId: chosenRecipeId
            ))
        }
        UserDefaults.standard.set(true, forKey: Self.userUndidKey)
        session.clearRecipe()
        session.clearColorGrade()
        clear()
    }

    func applySuggestedLook(session: CameraSession) {
        guard let look = suggestedLook else { return }
        Analytics.shared.track("look_applied", props: [
            "look_id": look.id,
            "source": "suggested",
            "rank": "1",
            "auto_applied": "0",
            "run_id": lastRunId ?? "",
        ])
        // Tapping Apply on the chip makes it the user's pick (selfie AO won't replace it).
        session.setActiveLook(look, owner: .user)
        suggestedLook = nil
        phase = .ready
    }

    /// Called before a camera flip: AO's result belongs to the old camera.
    /// Clears only what AO itself set — never a user-chosen recipe or look.
    func resetForCameraFlip(session: CameraSession) {
        // Read these BEFORE clear(): clear() nils chosenRecipeId and autoAppliedLookId.
        let aoRecipeId = chosenRecipeId
        let aoLookId = autoAppliedLookId
        guard phase.isRunning || aoRecipeId != nil else { return }
        if let aoLookId, session.activeCreativeLook?.id == aoLookId {
            session.clearActiveLook()
        }
        if session.colorGradeOwner == .auto {
            session.clearColorGrade()
        }
        if let aoRecipeId, session.appliedRecipeId == aoRecipeId {
            session.appliedRecipeId = nil
            session.appliedRecipeTitle = nil
        }
        session.setSubjectAreaMonitoring(false)
        session.pendingBracket = nil
        clear() // bumps runGeneration (cancels an in-flight run), resets phase,
                // verifyWarning, suggestedLook, also-try, scene-changed chip
        Analytics.shared.track("ao_reset_on_flip", props: [
            "recipe_id": aoRecipeId ?? "", "cleared_look": aoLookId ?? "",
        ])
    }

    func clear() {
        cloudRefineTask?.cancel()
        cloudRefineTask = nil
        sceneWatchTask?.cancel()
        sceneWatchTask = nil
        captureWindowTask?.cancel()
        captureWindowTask = nil
        overrideInactivityTask?.cancel()
        overrideInactivityTask = nil
        pendingOverrideRunId = nil
        pendingOverrideSession = nil
        isCloudRefining = false
        runGeneration &+= 1
        phase = .idle
        beforeSnapshot = nil; afterSnapshot = nil; diffs = []; advancedDiffs = []
        reasonNote = nil; tips = []; chosenRecipeId = nil; chosenRecipeTitle = nil
        verifyWarning = nil; agentBaseline = nil; isDirtyOverride = false
        teachWhy = nil; coachOnly = nil; panCue = nil; senseSummary = nil
        suggestedLook = nil
        autoAppliedLookId = nil
        agentColorGrade = .identity
        agentTargets = nil
        selfieAutoApplied = nil
        alsoTryRecipeId = nil; alsoTryRecipeTitle = nil; alsoTryProbability = nil
        sceneChangedSuggestion = nil
        applyFeedbackToken = 0
        lastVerifyTelemetry = [:]
        lastSceneNote = ""
        lastServedScorer = nil
        lastScorerConfidence = nil
        lastTopFeatures = []
        lastTop2Margin = nil
        lastVerifySnapshot = nil
    }

    // MARK: - Staged recipe pinning

    /// Why a run skipped scoring. Also-try is a one-shot for the tap that
    /// requested it; Library staging and a user-applied recipe keep pinning
    /// until the user clears them.
    enum RecipePinReason: String {
        case alsoTry = "also_try"
        case staged = "staged"
        case userApplied = "user_applied"
    }

    struct RecipePin: Equatable {
        var recipeId: String
        var reason: RecipePinReason
    }

    /// Which recipe, if any, pins the run and skips scoring. Only a recipe
    /// the *user* picked may pin: AO's own previous pick is also written to
    /// `session.appliedRecipeId`, and feeding that back as "staged" skipped
    /// scoring forever — one Panning pick then stuck across every scene,
    /// re-run and camera flip.
    ///
    /// Also-try wins for the run that consumed the tap, then drops out so
    /// the next Auto Optimize scores again. A Library-staged recipe still
    /// pins later runs. A recipe the user applied (picker / Apply) pins
    /// while it differs from AO's last pick.
    /// Selfie-pack and other iOS-only library recipes never pin: they are not in the
    /// server recommender catalog or the scorer, so AO scores normally and the look stays active.
    nonisolated static func recipePin(
        alsoTry: String?,
        staged: String?,
        applied: String?,
        aoChosen: String?
    ) -> RecipePin? {
        if let alsoTry, !isIOSOnlyLibraryRecipe(alsoTry) {
            return RecipePin(recipeId: alsoTry, reason: .alsoTry)
        }
        if let staged, !isIOSOnlyLibraryRecipe(staged) {
            return RecipePin(recipeId: staged, reason: .staged)
        }
        guard let applied, !isIOSOnlyLibraryRecipe(applied) else { return nil }
        guard applied != aoChosen else { return nil }
        return RecipePin(recipeId: applied, reason: .userApplied)
    }

    nonisolated static func pinnedRecipeId(staged: String?, applied: String?, aoChosen: String?) -> String? {
        recipePin(alsoTry: nil, staged: staged, applied: applied, aoChosen: aoChosen)?.recipeId
    }

    /// Additive success-event fields so a pinned run can be told apart from
    /// a scored choice. Empty strings when the scorer picked the recipe.
    nonisolated static func pinTelemetryProps(pin: RecipePin?) -> [String: String] {
        [
            "pin_recipe_id": pin?.recipeId ?? "",
            "pin_reason": pin?.reason.rawValue ?? "",
        ]
    }

    /// Rebuild the pin recorded on the success event. `wasStaged` is the
    /// decide() outcome, so a skipped pin (unknown id) stays unpinned.
    nonisolated static func resolvedPin(recipeId: String?, reason: String?, wasStaged: Bool) -> RecipePin? {
        guard wasStaged, let recipeId else { return nil }
        let parsed = reason.flatMap(RecipePinReason.init(rawValue:)) ?? .staged
        return RecipePin(recipeId: recipeId, reason: parsed)
    }

    nonisolated static func isSelfieRecipe(_ id: String) -> Bool {
        id.hasPrefix("selfie-")
    }

    /// Selfie pack plus everyday / night / color-look / video packs.
    nonisolated static func isIOSOnlyLibraryRecipe(_ id: String) -> Bool {
        BundledPresets.isIOSOnlyLibraryRecipe(id)
    }

    /// Pure verify-note copy: the yield note (if any) first, then what the
    /// closed loop did. Multi-stop misses are stated plainly — "A bit bright"
    /// hid ~2–7 stop misses.
    ///
    /// P0 (build 78): the old copy reported `|initialError|` as the correction
    /// ("Brightened 5 stops, still a bit dark") while the frame was still ~5
    /// stops under — it never measured what the loop actually achieved. The
    /// claim is now the measured change, `residual − initialError` (+ =
    /// brighter), and a remaining multi-stop miss is stated in stops.
    nonisolated static func verifyNotes(residual: Double, iterations: Int, initialError: Double, yieldNote: String?) -> [String] {
        var notes: [String] = []
        if let yieldNote { notes.append(yieldNote) }
        func stopsText(_ v: Double) -> String {
            let n = Int(abs(v).rounded())
            return "\(n) " + (n == 1 ? "stop" : "stops")
        }
        let achieved = residual - initialError // + = the loop made the frame brighter
        if iterations > 0, abs(achieved) >= 0.5,
           // Only claim a correction that moved toward the target.
           (initialError < 0) == (achieved > 0) {
            let direction = achieved > 0 ? "Brightened" : "Darkened"
            if abs(residual) >= 1 {
                let still = residual < 0 ? "still ~\(stopsText(residual)) too dark" : "still ~\(stopsText(residual)) too bright"
                notes.append("\(direction) \(stopsText(achieved)), \(still)")
            } else if abs(residual) > 0.3 {
                let still = residual < 0 ? "still a bit dark" : "still a bit bright"
                notes.append("\(direction) \(stopsText(achieved)), \(still)")
            } else {
                notes.append("\(direction) \(stopsText(achieved))")
            }
        } else if abs(residual) >= 1 {
            // Say how far off: "A bit bright" hid a ~2–7 stop miss.
            let stops = String(format: "%.0f", abs(residual))
            notes.append(residual < 0 ? "~\(stops) stops too dark" : "~\(stops) stops too bright")
        } else if abs(residual) > 0.3 {
            notes.append(residual < 0 ? "A bit dark" : "A bit bright")
        }
        return notes
    }

    // MARK: - Pass 1 (on-device ML loop: features → score → solve → apply → verify)

    /// Local-first Auto Optimize. The happy path never calls the network.
    ///
    /// 0. Converge: AE to a converged auto state first — clears any stale
    ///    custom-exposure lock and anchors E_auto to the metered light level.
    /// 1. Features: the `SceneSensor` snapshot (refreshed synchronously on tap
    ///    when stale > 1 s).
    /// 2. Score: `RecipeScorer` over all ten bundled recipes (the reference
    ///    card is never a candidate); a staged recipe skips scoring.
    /// 3. Solve: `SettingsSolver` + `ExposurePlanner` turn the recipe +
    ///    features into dial targets from the converged E_auto.
    /// 4. Apply: `applyPhoneTargets` — never `setEV` after custom exposure.
    /// 5. Verify: closed-loop settle + read-back; ≤2 ISO corrections while
    ///    |offset − targetEV| > 0.15 EV; diff chips show read-back values.
    func run(
        session: CameraSession,
        entitlements: EntitlementsStore,
        preferStagedRecipeId: String?,
        pinReason: String? = nil,
        sceneNote: String = "",
        elevationDegrees: Double? = nil,
        handShake: Double? = nil,
        isTripodSteady: Bool? = nil,
        trigger: String = "manual",
        parentRunId: String? = nil
    ) async {
        guard !phase.isRunning else {
            log.info("run skipped — already running")
            return
        }
        guard canRun(entitlements: entitlements) else {
            phase = .error("Free Peek limit reached — try again tomorrow or go Pro")
            Analytics.shared.track("auto_optimize_fail", props: ["error_code": "quota", "error_class": "quota", "path": "local", "trigger": trigger])
            log.info("run blocked — quota")
            return
        }

        // An applied recipe leaves the exposure alone until this run is over.
        session.beginExposureUse()
        defer { session.endExposureUse() }

        cloudRefineTask?.cancel()
        isCloudRefining = false
        sceneWatchTask?.cancel()
        captureWindowTask?.cancel()
        captureWindowTask = nil
        // `pillStatus` shows verifyWarning ahead of the phase: a stale warning
        // from the previous run hid this run entirely (an automatic
        // subject-change re-run converged, re-locked and looked like nothing
        // happened under "A bit bright").
        verifyWarning = nil
        runGeneration &+= 1
        let generation = runGeneration
        lastTrigger = trigger
        lastSceneNote = sceneNote
        let startedAt = Date()
        let runId = UUID().uuidString
        lastRunId = runId
        telemetryRunId = runId
        lastRunDate = Date()
        // A new run drops any armed override label from the previous run.
        pendingOverrideRunId = nil
        overrideInactivityTask?.cancel()
        overrideInactivityTask = nil
        pendingOverrideSession = nil
        let perfId = AOPerf.begin(runId: runId)
        // Funnel contract: exactly one `auto_optimize_start` per run, emitted
        // at the true start — the guards above have already returned for
        // skipped (already running) and blocked (quota) attempts, so those
        // never count as starts. Pairs with `auto_optimize_success` by run_id.
        Analytics.shared.track("auto_optimize_start", props: Self.startProps(runId: runId, trigger: trigger, parentRunId: parentRunId))
        // Workstream E stage timing (telemetry-only, gated, non-blocking).
        let stageTimer = OptimizeStageTimer(
            sink: Analytics.shared,
            enabled: { FeatureFlags().optimizeStageTimingEnabled },
            runId: runId,
            trigger: trigger,
            lens: session.isFront ? "front" : "back"
        )
        stageTimer.beginRun()
        stageTimer.beginStage(.aeConvergence)
        let isFirstSuccessPending = !UserDefaults.standard.bool(
            forKey: PushNotificationManager.hasCompletedFirstAutoOptimizeKey
        )

        func wasCancelled(stage: String) -> Bool {
            guard runGeneration != generation else { return false }
            Analytics.shared.track("auto_optimize_cancel", props: [
                "latency_ms": "\(Int(Date().timeIntervalSince(startedAt) * 1000))",
                "stage": stage,
            ])
            AOPerf.end(perfId, outcome: "cancelled")
            stageTimer.finish(outcome: "cancelled")
            return true
        }

        // --- 0. AE converge ----------------------------------------------------
        // Meter from a converged auto state: continuous AE at zero bias clears
        // any stale custom-exposure lock from a previous run, and the snapshot
        // anchors E_auto to the metered light level — not the tone-mapped
        // probe brightness the system AE already normalized.
        // Thermal .critical: rules scorer + system auto exposure (no custom).
        let thermalCritical = isThermalCritical
        phase = .sensing("Reading light…")
        // Hoisted: the snapshot's frame timestamp must postdate convergence
        // (A5) — frames exposed under a previous run's custom exposure would
        // anchor E_auto to the wrong light level.
        var convergedAt = Date.distantPast
        // Hoisted: the run's metered anchor, carried into the Pass 2 context so
        // the server's absolute shutter/ISO are re-planned from it (Section B).
        var convergedEAuto = 0.0
        var aeTimedOut = false
        var aeTimeoutOffset: Float = 0
        do {
            let converge = try await session.convergeAutoExposure()
            convergedAt = converge.convergedAt
            convergedEAuto = converge.eAuto
            aeTimedOut = converge.timedOut
            aeTimeoutOffset = converge.exposureTargetOffset
            if converge.timedOut {
                var aeProps: [String: String] = [
                    "run_id": runId,
                    "trigger": trigger,
                    "exposure_target_offset": String(format: "%.2f", converge.exposureTargetOffset),
                    "adjusting": converge.isAdjustingExposure ? "1" : "0",
                ]
                // wasLensSwitching: no reliable signal exists at this site
                // today, so it is reported as "unknown", never fabricated.
                aeProps.merge(AEDiagnostics.timeoutProps(
                    lens: session.isFront ? "front" : "back",
                    phaseAtTimeout: "sensing",
                    wasLensSwitching: nil,
                    wasCaptureInFlight: isUserCaptureInFlight,
                    exposureLocked: session.exposureLocked
                )) { _, new in new }
                Analytics.shared.track("ae_converge_timeout", props: aeProps)
                // A slow AE that still landed close is diagnostic only.
                // Fallback is reserved for a meter that is still far off.
                if AEConvergencePolicy.shouldRecordFallback(
                    timedOut: true, offset: converge.exposureTargetOffset) {
                    stageTimer.recordFallback(reason: "ae_converge_timeout")
                }
            }
        } catch {
            if wasCancelled(stage: "converge") { return }
            // Task cancelled without a generation bump — stop quietly.
            AOPerf.end(perfId, outcome: "cancelled")
            return
        }

        // P0 safety rail (b): what auto exposure looked like before AO touched
        // anything — the darkening guard compares against this.
        let lumaBefore = session.measuredPreviewLuma()

        stageTimer.endStage(.aeConvergence, next: .inference)
        // --- 1. Features -----------------------------------------------------
        // If warmup is still compiling, wait here rather than letting the
        // first Vision perform land inside this stage. The wait covers
        // the gating stages only — optical flow warms in the background,
        // and a first tap that beats it scores without motion features
        // instead of waiting (see `VisionWarmup.opticalFlowWarmupPending`).
        // Camera startup is never blocked on this wait.
        let warmupFinishedBefore = VisionWarmup.isFinished
        let warmupWaitStarted = Date()
        await VisionWarmup.waitUntilReady()
        if let warmupProps = VisionWarmup.firstAutoOptimizeTelemetry(
            finishedBefore: warmupFinishedBefore,
            waitedMs: Int(Date().timeIntervalSince(warmupWaitStarted) * 1000)
        ) {
            var props = warmupProps
            props["run_id"] = runId
            props["trigger"] = trigger
            Analytics.shared.track("vision_warmup_ao", props: props)
        }
        phase = .sensing("Reading scene…")
        let metering = session.meteringSample()
        // A not-yet-converged meter (timeout) under-reads the light.
        convergedEAuto = ExposurePlanner.compensatedEAuto(
            product: convergedEAuto, exposureTargetOffset: metering.exposureTargetOffset)
        await SceneSensor.shared.updateMetering(metering)
        if let elevationDegrees, let handShake {
            await SceneSensor.shared.updatePose(elevationDegrees: elevationDegrees, handShakeRadPerSec: handShake)
        }

        // Inference-stage attribution: whether this run paid a synchronous
        // `refreshNow` pass (vs scoring the cached snapshot) and, when it
        // did, the pass's per-stage timings. Merged into the success (and
        // post-sensing failure) props below; the aggregate `stage_inference_ms`
        // on `optimize_latency_summary` is unchanged.
        var inferenceUsedRefresh = false
        var inferenceStageTimings: InferenceStageTimings?
        let features: SceneFeatures
        do {
            var snapshot = await SceneSensor.shared.current()
            // A5: the snapshot must postdate AE convergence — a 1 Hz tick
            // that ran during convergence saw frames exposed under the
            // previous run's custom exposure. refreshNow is already budgeted.
            if snapshot.age > 1.0 || snapshot.predatesConvergence(convergedAt) {
                // Snapshot older than 1 s or predating convergence — one
                // synchronous full pass before scoring.
                phase = .sensing("Reading light…")
                inferenceUsedRefresh = true
                guard let fresh = await SceneSensor.shared.refreshNow(metering: metering, note: sceneNote) else {
                    phase = .error("Camera not ready — try again")
                    var failProps: [String: String] = [
                        "error_code": "no_frame", "error_class": "no_frame",
                        "path": "local", "trigger": trigger,
                        // Same run identity + tap→fail duration as
                        // `auto_optimize_success` (`latency_ms` from the
                        // run's `startedAt`), so failures time-box too.
                        "run_id": runId,
                        "latency_ms": "\(Int(Date().timeIntervalSince(startedAt) * 1000))",
                    ]
                    // The refresh was attempted and produced no frame; its
                    // timings were reset at pass start, so the stage props
                    // read "" rather than a previous pass's numbers.
                    failProps.merge(Self.inferenceStageProps(
                        usedRefreshNow: inferenceUsedRefresh,
                        timings: await SceneSensor.shared.lastRefreshStageTimings
                    )) { _, new in new }
                    Analytics.shared.track("auto_optimize_fail", props: failProps)
                    AOPerf.end(perfId, outcome: "no-frame")
                    return
                }
                inferenceStageTimings = await SceneSensor.shared.lastRefreshStageTimings
                snapshot = SceneSnapshot(features: fresh, age: 0, frameAt: Date())
            }
            var f = snapshot.features
            // Stamp tap-time state: the note (intent) the user typed, the live
            // metering, and the pose from this exact tap.
            f.recipeIntent = IntentMatcher.match(note: sceneNote)
            f.meteredExposureSeconds = metering.exposureSeconds
            f.meteredISO = metering.iso
            f.exposureTargetOffset = metering.exposureTargetOffset
            f.exposureWasCustom = metering.wasCustom
            f.isFrontCamera = session.isFront
            if let elevationDegrees { f.cameraElevationDegrees = Float(elevationDegrees) }
            if let handShake { f.handShakeRadPerSec = Float(handShake) }
            if let isTripodSteady { f.isTripodSteady = isTripodSteady }
            features = f
        }

        // --- 2. Score ---------------------------------------------------------
        if wasCancelled(stage: "sense") { return }
        phase = .reasoning("Matching a recipe…")
        // Always score JSON: it is the served baseline in shadow mode, and
        // the thermal-critical fallback. Core ML runs beside it when a model
        // is available, shadow (or the experimental serve toggle) is on, and
        // the device is not thermal-critical. The user still sees JSON's
        // pick unless they opted into serving Core ML.
        let scored = scoreRecipes(features: features, thermalCritical: thermalCritical)
        lastServedScorer = scored.comparison.served
        let scores = scored.servedScores
        Analytics.shared.track(
            "recipe_scorer_shadow",
            props: Self.shadowTelemetryProps(
                runId: runId, trigger: trigger, comparison: scored.comparison))
        guard let decision = RecipeDecider.decide(
            scores: scores,
            features: features,
            stagedRecipeId: preferStagedRecipeId
        ) else {
            phase = .error("No recipe matched the scene — try again")
            var failProps: [String: String] = [
                "error_code": "no_recipe", "error_class": "no_recipe",
                "path": "local", "trigger": trigger,
                // Same run identity + tap→fail duration as
                // `auto_optimize_success` (`latency_ms` from the
                // run's `startedAt`), so failures time-box too.
                "run_id": runId,
                "latency_ms": "\(Int(Date().timeIntervalSince(startedAt) * 1000))",
            ]
            failProps.merge(Self.inferenceStageProps(
                usedRefreshNow: inferenceUsedRefresh,
                timings: inferenceStageTimings
            )) { _, new in new }
            Analytics.shared.track("auto_optimize_fail", props: failProps)
            AOPerf.end(perfId, outcome: "no-recipe")
            return
        }

        guard let recipe = BundledPresets.recipe(id: decision.recipeId) else {
            phase = .error("Unknown recipe — try again")
            AOPerf.end(perfId, outcome: "unknown-recipe")
            return
        }

        // --- 3. Solve ----------------------------------------------------------
        let solveContext = SettingsSolver.SolveContext(
            frameWidthPx: session.videoFrameWidth ?? 1920,
            fieldOfViewDegrees: session.activeFieldOfViewDegrees() ?? 70,
            currentWBGains: session.currentWhiteBalanceGains()
        )
        var solution = SettingsSolver.solve(
            recipeId: recipe.id,
            features: features,
            capabilities: session.capabilities,
            context: solveContext,
            forceSystemAutoExposure: thermalCritical
        )

        // --- 3b. Selfie-aware AO (front camera + face) -------------------------
        // AO's targets (+ AO's own look) pass through SelfieAutoPolicy: on the
        // front camera with a real face it picks a selfie look from the scene and
        // merges the preset's capture light (AO exposure / WB stay authoritative).
        // Back camera / no face → unchanged. A forced or user-picked look wins.
        let selfieDecision = Self.selfieDecision(
            features: features, solution: solution, session: session)
        var selfieTargets = Self.selfieApplyTargets(selfieDecision, aoTargets: solution.phoneTargets)
        // (e) Front flash: ON only for the selfie Low Light look on a camera with
        // a Retina Flash — never for a non-selfie look (build 78 showed the flash
        // ON under "Cool Blue").
        selfieTargets.targets.flash = FrontFlashPolicy.resolve(
            requested: selfieTargets.targets.flash,
            isFront: session.isFront,
            finalLookId: selfieDecision.choice?.look.id,
            retinaFlashSupported: session.supportsFrontFlash)
        if session.isFront, aoTurnedFlashOn, selfieTargets.targets.flash == nil, session.flash == .on {
            // A previous AO run turned the front flash on; this run's look doesn't want it.
            session.flash = .off
            aoTurnedFlashOn = false
        }

        // Never write a custom exposure the live preview cannot survive:
        // an untrustworthy post-timeout meter, or a plan already darker
        // than the darkening guard allows. Stay on continuous auto instead
        // of flashing near-black and reverting.
        if entitlements.canApplyDials,
           let skipReason = Self.customExposureSkipReason(
            targets: selfieTargets.targets,
            eAuto: convergedEAuto,
            targetEV: solution.targetEV ?? 0,
            aeTimedOut: aeTimedOut,
            aeOffset: aeTimeoutOffset) {
            selfieTargets.targets = ExposureSafetyGuard.strippingCustomExposure(selfieTargets.targets)
            solution.phoneTargets = ExposureSafetyGuard.strippingCustomExposure(solution.phoneTargets)
            solution.targetEV = nil
            solution.clampMessages.append(skipReason)
        }

        stageTimer.endStage(.inference, next: .apply)
        // --- 4. Apply ----------------------------------------------------------
        if wasCancelled(stage: "apply") { return }
        phase = .applying(selfieDecision.choice.map { "Applying \($0.look.displayName)…" }
            ?? "Applying \(decision.recipeTitle)…")
        beforeSnapshot = snap(session)
        session.releaseRecipeExposure() // this run's exposure replaces the recipe's
        var wroteTargets = false
        if entitlements.canApplyDials {
            agentTargets = selfieTargets.targets
            wroteTargets = await session.applyPhoneTargets(selfieTargets.targets)
            // "Reset camera" / flip / pause during the apply: nothing more may land.
            if wasCancelled(stage: "apply_targets") { return }
            if selfieTargets.targets.flash?.lowercased() == "on", session.flash == .on {
                aoTurnedFlashOn = true
            } else if selfieTargets.targets.flash?.lowercased() == "off" {
                aoTurnedFlashOn = false
            }
            if let coach = selfieTargets.apertureCoach {
                session.simulatedApertureCoach = coach
            }
            if let choice = selfieDecision.choice {
                if choice.meterOnFace { _ = await session.meterOnDetectedFace() }
                if wasCancelled(stage: "meter_on_face") { return }
                if choice.lockWhiteBalanceAfterAE { await session.lockWhiteBalanceAfterExposureSettles() }
            }
        }
        session.clampMessages.append(contentsOf: solution.clampMessages)

        // Coach-only path (free tier: dials locked) — show the solved values.
        if !entitlements.canApplyDials {
            afterSnapshot = recommendedSnapshot(from: solution, session: session)
            agentBaseline = afterSnapshot
            diffs = buildDiffs(beforeSnapshot, afterSnapshot, session.clampMessages)
            publishDecision(decision, recipe: recipe, features: features, solution: solution, session: session, runId: runId, selfie: selfieDecision, trigger: trigger)
            diffs.append(contentsOf: colorGradeDiffs(session.colorGrade))
            phase = .ready
            applyFeedbackToken &+= 1
            captureAppliedDials(session: session, recipeId: recipe.id)
            let latencyMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            log.info("ready (coach-only) recipe=\(recipe.id, privacy: .public) latency=\(latencyMs)ms")
            var successProps: [String: String] = [
                "recipe_id": recipe.id,
                "latency_ms": "\(latencyMs)",
                "path": "local",
                "coach_only": "1",
                "run_id": runId,
                "parent_run_id": parentRunId ?? "",
                "features_v": "\(SceneFeatures.currentSchemaVersion)",
                "feature_vector": Self.quantizedVector(features),
                "top3": Self.top3Scores(scores),
                "thermal_state": Self.thermalStateName,
                "gpu_stats": Self.gpuStatsProvenance(features),
                "scene_label_top": features.sceneLabels?.first?.identifier ?? "",
                "served_scorer": scored.comparison.served,
            ]
            successProps.merge(Self.recipeIdentityProps(
                appliedRecipeId: recipe.id, scores: scores, wasStaged: decision.wasStaged
            )) { _, new in new }
            successProps.merge(Self.inferenceStageProps(
                usedRefreshNow: inferenceUsedRefresh,
                timings: inferenceStageTimings
            )) { _, new in new }
            successProps.merge(Self.telemetryV2Props(
                features: features,
                solution: solution,
                residualEV: nil,
                verifyIterations: 0,
                lensDeviceType: session.readbackState().lensDeviceType
            )) { _, new in new }
            successProps.merge(Self.propensityProps(scores: scores, decision: decision)) { _, new in new }
            successProps.merge(Self.pinTelemetryProps(
                pin: Self.resolvedPin(recipeId: preferStagedRecipeId, reason: pinReason, wasStaged: decision.wasStaged)
            )) { _, new in new }
            successProps.merge(Self.shadowSuccessProps(scored.comparison)) { _, new in new }
            successProps.merge(Self.colorGradeTelemetryProps(session.colorGrade)) { _, new in new }
            let skippedVerify = ExposureVerifyLoop.telemetryProps(
                residualEV: nil, iterations: 0, isoCorrections: 0,
                shutterCorrections: 0, clamped: false, initialError: nil,
                verified: false, ran: false)
            successProps.merge(skippedVerify) { _, new in new }
            lastVerifyTelemetry = skippedVerify
            lastVerifySnapshot = ProTuneCaptureMetadata.ExposureVerify(
                ran: false, converged: false, residualEV: nil, iterations: 0,
                status: "skipped", clamped: false
            )
            Analytics.shared.track("auto_optimize_success", props: successProps)
            stageTimer.endStage(.apply)
            stageTimer.finish(outcome: "ready_coach_only")
            AOPerf.end(perfId, outcome: "ready-coach-only")
            consumeSharedFreeIfNeeded(entitlements)
            scheduleCaptureWindowCheck(runId: runId, recipeId: recipe.id)
            maybeCaptureOptInBracket(session: session, runId: runId, recipeId: recipe.id,
                                     features: features, coachOnly: true,
                                     solution: solution, verifyResidualEV: nil,
                                     lensDeviceType: session.readbackState().lensDeviceType)
            return
        }

        stageTimer.endStage(.apply, next: .verify)
        // --- 5. Verify: closed-loop settle + read-back + correct ---------------
        phase = .verifying("Checking exposure…")
        var verifyNotes: [String] = []

        // Closed-loop correction against the planner's targetEV: wait for the
        // write to land (completion + ~2 frames), compare exposureTargetOffset,
        // correct ISO while |offset − targetEV| > 0.15 EV (≤2 iterations).
        // Replaces the old single >1-stop nudge.
        // The residual is hoisted into the AO Ready telemetry (Phase 3).
        var verifyResidualEV: Double? = nil
        var verifyIterations = 0
        var verifyISOCorrections = 0
        var verifyShutterCorrections = 0
        var verifyClamped = false
        var verifyInitialError: Double? = nil
        var verifyVerified = false
        var verifyRan = false
        /// Residual kept for telemetry even if the darkening guard later
        /// clears `verifyResidualEV` for the UI / bracket path.
        var verifyResidualForTelemetry: Double? = nil
        var verifyDurationMs: Int? = nil
        var shutterYieldNote: String? = nil
        if let targetEV = solution.targetEV,
           solution.phoneTargets.exposureDurationSec != nil,
           entitlements.canApplyDials {
            let verifyStart = Date()
            let v = await session.verifyExposure(
                targetEV: targetEV,
                priority: solution.priority,
                shutterCapSeconds: solution.shutterCapSeconds)
            // Part 0.3: wall time of the verify loop (ms).
            verifyDurationMs = Int(Date().timeIntervalSince(verifyStart) * 1000)
            verifyRan = true
            verifyIterations = v.iterations
            verifyISOCorrections = v.isoCorrections
            verifyShutterCorrections = v.shutterCorrections
            verifyClamped = v.clamped
            verifyInitialError = v.initialError
            verifyVerified = v.verified
            if v.verified {
                verifyResidualEV = v.residualEV
                verifyResidualForTelemetry = v.residualEV
                // Bright light shortened the recipe's creative shutter — say so
                // plainly, first.
                shutterYieldNote = solution.clampMessages.first(where: { $0.hasPrefix("Bright light:") })
                verifyNotes = Self.verifyNotes(
                    residual: v.residualEV, iterations: v.iterations,
                    initialError: v.initialError, yieldNote: shutterYieldNote)
                var verifyProps: [String: String] = [
                    "run_id": runId,
                    "recipe_id": recipe.id,
                    "residual_ev": String(format: "%.2f", v.residualEV),
                    "iterations": "\(v.iterations)",
                    "clamped": v.clamped ? "1" : "0",
                ]
                verifyProps.merge(ExposureVerifyLoop.telemetryProps(
                    residualEV: v.residualEV,
                    iterations: v.iterations,
                    isoCorrections: v.isoCorrections,
                    shutterCorrections: v.shutterCorrections,
                    clamped: v.clamped,
                    initialError: v.initialError,
                    verified: v.verified,
                    ran: true
                )) { _, new in new }
                Analytics.shared.track("auto_optimize_verify", props: verifyProps)
            }
        } else {
            try? await Task.sleep(nanoseconds: 300_000_000) // let hardware settle
        }
        if wasCancelled(stage: "verify") { return }
        session.refreshReadouts()
        let readback = session.readbackState()

        if solution.phoneTargets.exposureDurationSec != nil {
            if readback.exposureMode != "custom" {
                verifyNotes.append("Custom exposure not held (\(readback.exposureMode)) — values below are guidance.")
            } else if let want = solution.phoneTargets.exposureDurationSec, want > 0 {
                let drift = abs(readback.exposureDuration - want) / want
                if drift > 0.15 {
                    verifyNotes.append("Shutter read back \(RecipeCameraMapper.formatShutter(readback.exposureDuration)) vs solved \(RecipeCameraMapper.formatShutter(want)).")
                }
            }
        }
        if let wantISO = solution.phoneTargets.iso.flatMap({ Float($0) }), wantISO > 0 {
            let drift = abs(readback.iso - wantISO) / wantISO
            if drift > 0.15 {
                verifyNotes.append("ISO read back \(RecipeCameraMapper.formatISO(readback.iso)) vs solved \(RecipeCameraMapper.formatISO(wantISO)).")
            }
        }

        // --- 5b. P0 darkening guard (b) ---------------------------------------
        // Whatever the loop claims, measure: if the frame came out > ~1 stop
        // darker than auto gave before (beyond the plan's own intent), or near
        // black, revert the exposure to continuous AE and say so honestly.
        // The revert is exposure-only: the run's focus decision (e.g. Sharp
        // and in Focus's locked single point) is not what the guard measured
        // and stays applied.
        let wroteCustom = selfieTargets.targets.exposureDurationSec != nil || selfieTargets.targets.iso != nil
        var exposureReverted = false
        if entitlements.canApplyDials {
            let inCustom = readback.exposureMode == "custom"
            let eAfter = readback.exposureDuration * Double(readback.iso)
            let measurement = ExposureSafetyGuard.Measurement(
                eAutoBefore: wroteCustom && convergedEAuto > 0 ? convergedEAuto : nil,
                eAfter: wroteCustom && inCustom && eAfter.isFinite && eAfter > 0 ? eAfter : nil,
                offsetAfter: inCustom ? Double(readback.exposureTargetOffset) : nil,
                lumaBefore: lumaBefore,
                lumaAfter: session.measuredPreviewLuma(),
                targetEV: solution.targetEV ?? 0)
            let verdict = ExposureSafetyGuard.evaluate(measurement)
            if case .revert(let stops, let nearBlack) = verdict {
                exposureReverted = true
                agentTargets = ExposureSafetyGuard.strippingCustomExposure(selfieTargets.targets)
                session.resetToContinuousAuto(reason: "ao_darkening_guard", preservingFocus: true)
                session.refreshReadouts()
                verifyNotes = [ExposureSafetyGuard.revertMessage(verdict) ?? "Kept auto exposure"]
                verifyResidualEV = nil
                Analytics.shared.track("ao_exposure_reverted", props: [
                    "run_id": runId,
                    "recipe_id": recipe.id,
                    "darkened_stops": String(format: "%.2f", stops),
                    "near_black": nearBlack ? "1" : "0",
                    "front": session.isFront ? "1" : "0",
                    "custom": wroteCustom ? "1" : "0",
                ])
            }
        }

        // Single status surface: verify notes go only to verifyWarning (AgentStatusPill).
        // Do NOT also append to session.clampMessages — that draws a duplicate banner.
        verifyWarning = verifyNotes.isEmpty ? nil : verifyNotes.joined(separator: " ")

        // Diff chips show the values READ BACK from the device, not the targets.
        afterSnapshot = snap(session)
        agentBaseline = afterSnapshot
        diffs = buildDiffs(beforeSnapshot, afterSnapshot, session.clampMessages)
        advancedDiffs = buildAdvancedDiffs(session: session)

        publishDecision(decision, recipe: recipe, features: features, solution: solution, session: session, runId: runId, selfie: selfieDecision, trigger: trigger, exposureReverted: exposureReverted)
        diffs.append(contentsOf: colorGradeDiffs(session.colorGrade))

        // A look suggestion may replace a minor note, never a real miss: the
        // device showed "Ready · Warm Pop" over a frame ~2 stops over.
        let majorMiss = (verifyResidualEV.map { abs($0) >= 1 } ?? false) || shutterYieldNote != nil
        if suggestedLook != nil, !majorMiss, !exposureReverted { verifyWarning = nil }
        phase = .ready
        applyFeedbackToken &+= 1
        captureAppliedDials(session: session, recipeId: recipe.id)
        let latencyMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        log.info("ready recipe=\(recipe.id, privacy: .public) diffs=\(self.coreDiffs.count) wroteTargets=\(wroteTargets) latency=\(latencyMs)ms")
        var successProps: [String: String] = [
            "recipe_id": recipe.id,
            "latency_ms": "\(latencyMs)",
            "path": "local",
            "trigger": trigger,
            "run_id": runId,
            "parent_run_id": parentRunId ?? "",
            "features_v": "\(SceneFeatures.currentSchemaVersion)",
            "feature_vector": Self.quantizedVector(features),
            "top3": Self.top3Scores(scores),
            "thermal_state": Self.thermalStateName,
            "gpu_stats": Self.gpuStatsProvenance(features),
            "scene_label_top": features.sceneLabels?.first?.identifier ?? "",
            "served_scorer": scored.comparison.served,
        ]
        successProps.merge(Self.recipeIdentityProps(
            appliedRecipeId: recipe.id, scores: scores, wasStaged: decision.wasStaged
        )) { _, new in new }
        successProps.merge(Self.inferenceStageProps(
            usedRefreshNow: inferenceUsedRefresh,
            timings: inferenceStageTimings
        )) { _, new in new }
        successProps.merge(Self.telemetryV2Props(
            features: features,
            solution: solution,
            residualEV: verifyResidualEV,
            verifyIterations: verifyIterations,
            lensDeviceType: readback.lensDeviceType,
            readbackShutterSec: readback.exposureDuration,
            readbackISO: readback.iso
        )) { _, new in new }
        successProps.merge(Self.propensityProps(scores: scores, decision: decision)) { _, new in new }
        successProps.merge(Self.pinTelemetryProps(
            pin: Self.resolvedPin(recipeId: preferStagedRecipeId, reason: pinReason, wasStaged: decision.wasStaged)
        )) { _, new in new }
        successProps.merge(Self.shadowSuccessProps(scored.comparison)) { _, new in new }
        successProps.merge(Self.colorGradeTelemetryProps(session.colorGrade)) { _, new in new }
        let verifyTelemetry = ExposureVerifyLoop.telemetryProps(
            residualEV: verifyResidualForTelemetry,
            iterations: verifyIterations,
            isoCorrections: verifyISOCorrections,
            shutterCorrections: verifyShutterCorrections,
            clamped: verifyClamped,
            initialError: verifyInitialError,
            verified: verifyVerified,
            ran: verifyRan,
            reverted: exposureReverted)
        successProps.merge(verifyTelemetry) { _, new in new }
        lastVerifyTelemetry = verifyTelemetry
        lastVerifySnapshot = ProTuneCaptureMetadata.ExposureVerify(
            ran: verifyRan,
            converged: ExposureVerifyLoop.convergenceStatus(
                verified: verifyVerified,
                residualEV: verifyResidualForTelemetry ?? 0,
                clamped: verifyClamped,
                ran: verifyRan,
                reverted: exposureReverted
            ) == "converged",
            residualEV: verifyResidualForTelemetry,
            iterations: verifyIterations,
            status: ExposureVerifyLoop.convergenceStatus(
                verified: verifyVerified,
                residualEV: verifyResidualForTelemetry ?? 0,
                clamped: verifyClamped,
                ran: verifyRan,
                reverted: exposureReverted
            ),
            clamped: verifyClamped
        )
        // Part 0.3: verify-loop wall time ("" when no verify ran).
        successProps["t_verify_ms"] = verifyDurationMs.map { "\($0)" } ?? ""
        Analytics.shared.track("auto_optimize_success", props: successProps)
        stageTimer.endStage(.verify)
        stageTimer.finish(outcome: "ready")
        AOPerf.end(perfId, outcome: "ready")
        consumeSharedFreeIfNeeded(entitlements)
        PushNotificationManager.shared.noteFirstSuccessfulAutoOptimize()
        scheduleCaptureWindowCheck(runId: runId, recipeId: recipe.id)
        maybeCaptureOptInBracket(session: session, runId: runId, recipeId: recipe.id,
                                 features: features, coachOnly: false,
                                 solution: solution, verifyResidualEV: verifyResidualEV,
                                 lensDeviceType: readback.lensDeviceType)

        // Pass 2: refine the LOCKED recipe with one still JPEG (never pixels for Pass 1).
        // Gate: the first successful optimize stays local-only, the toggle
        // gates the rest, and auto_first_capture never triggers a cloud call.
        // Each skip reason fires only when actually true (Section B).
        switch Self.cloudRefineGate(
            isFirstSuccessPending: isFirstSuccessPending,
            cloudRefineEnabled: Self.cloudRefineEnabled,
            trigger: trigger
        ) {
        case .allow:
            break
        case .skip(let reason):
            Analytics.shared.track("cloud_refine_skipped", props: ["reason": reason, "recipe_id": recipe.id])
            return
        }

        // Exposure anchor for Pass 2: re-plan the server's exposure from the
        // same metered E_auto with the recipe's priority/cap. Nil when Pass 1
        // wrote no custom exposure (HDR / system-auto / metering-missing /
        // thermal fallback) — Pass 2 then refines intent only, never exposure.
        let pass2Anchor: Pass2ExposureAnchor? = {
            // No Pass 2 exposure after a darkening revert, nor on the front camera.
            guard !exposureReverted, !session.isFront,
                  convergedEAuto > 0, solution.phoneTargets.exposureDurationSec != nil else { return nil }
            let motion = ExposurePlanner.MotionContext(
                handShakeRadPerSec: Double(features.handShakeRadPerSec),
                frameWidthPx: solveContext.frameWidthPx,
                fieldOfViewDegrees: solveContext.fieldOfViewDegrees,
                isTripodSteady: features.isTripodSteady,
                subjectRelativeSpeedPxPerSec: Double(features.subjectRelativeSpeedPxPerSec))
            let limits = ExposurePlanner.DeviceLimits(
                minShutterSeconds: session.capabilities.minExposureSeconds,
                maxShutterSeconds: session.capabilities.maxExposureSeconds,
                minISO: session.capabilities.minISO,
                maxISO: session.capabilities.maxISO)
            return Pass2ExposureAnchor(
                eAuto: convergedEAuto,
                priority: solution.priority,
                motion: motion,
                limits: limits)
        }()

        let probe = await SceneSensor.shared.latestJPEG()
        startSceneChangeWatch(session: session, recipeId: recipe.id, baselineEV: features.sceneEV100, generation: generation)
        schedulePass2CloudRefine(
            session: session,
            entitlements: entitlements,
            recipe: recipe,
            sceneNote: sceneNote,
            probeJPEG: probe,
            generation: generation,
            wroteDials: entitlements.canApplyDials,
            pass2Anchor: pass2Anchor
        )
    }

    /// Publishes the scored decision to the UI-facing state.
    private func publishDecision(
        _ decision: RecipeDecision,
        recipe: Recipe,
        features: SceneFeatures,
        solution: SettingsSolver.Solution,
        session: CameraSession,
        runId: String,
        selfie: SelfieAutoPolicy.Decision = .unchanged(.backCamera),
        trigger: String = "manual",
        exposureReverted: Bool = false
    ) {
        chosenRecipeId = decision.recipeId
        chosenRecipeTitle = decision.recipeTitle
        lastScorerConfidence = decision.probability
        lastTopFeatures = decision.scores.first(where: { $0.recipeId == decision.recipeId })?.topFeatures
            ?? decision.scores.first?.topFeatures
            ?? []
        let topP = decision.scores.first?.probability ?? decision.probability
        let secondP = decision.scores.dropFirst().first?.probability ?? 0
        lastTop2Margin = topP - secondP
        reasonNote = decision.reason
        teachWhy = decision.teachWhy
        senseSummary = decision.senseSummary
        tips = recipe.tips + solution.extraTips
        coachOnly = solution.coachOnly
        panCue = solution.panCue
        session.apertureGuidance = solution.apertureGuidance
        session.appliedRecipeId = recipe.id
        session.appliedRecipeTitle = decision.recipeTitle
        if decision.showAlsoTry, let runner = decision.runnerUp {
            alsoTryRecipeId = runner.recipeId
            alsoTryRecipeTitle = BundledPresets.recipe(id: runner.recipeId)?.title ?? runner.recipeId
            alsoTryProbability = runner.probability
        } else {
            alsoTryRecipeId = nil; alsoTryRecipeTitle = nil; alsoTryProbability = nil
        }

        autoAppliedLookId = nil
        selfieAutoApplied = nil
        var grade = ColorGradePlanner.planForAutoApply(features: features)
        if exposureReverted, grade.luminosity > 0 {
            // The darkening guard discarded the planned exposure and the
            // camera fell back to system AE, which already meters the scene
            // to its own target. A positive luminosity lift was planned
            // against the discarded exposure — baked on top of the fallback
            // it double-brightens and lifts the blacks. Drop the lift; the
            // hue/saturation correction is exposure-independent and stays.
            grade.luminosity = 0
        }
        session.setColorGrade(grade, owner: .auto)
        agentColorGrade = grade
        if let props = SelfieAutoPolicy.telemetryProps(selfie, trigger: trigger, runId: runId) {
            Analytics.shared.track("selfie_auto", props: props)
        }
        switch selfie {
        case .apply(let choice):
            // Selfie wins on front (replaces AO's / LookSuggester's look). The preset's
            // light was merged into AO's targets above — don't re-apply it here.
            session.setActiveLook(choice.look, owner: .auto, applySelfieLight: false)
            autoAppliedLookId = choice.look.id
            suggestedLook = nil
            selfieAutoApplied = SelfieAutoApplied(
                lookId: choice.look.id, reason: choice.pick.reason,
                faceBox: choice.faceBox, runId: runId)
            Analytics.shared.track("look_applied", props: [
                "look_id": choice.look.id,
                "source": "selfie_auto",
                "rank": "1",
                "auto_applied": "1",
                "run_id": runId,
            ])
            return
        case .keepLook:
            // A forced / user-picked look owns the finder — never clobber it.
            return
        case .unchanged:
            break
        }

        // Look: ported heuristic — auto-apply ≥ 0.6 confidence, else a chip.
        if let suggested = LookSuggester.suggest(features: features) {
            if suggested.confidence >= LookSuggester.autoApplyThreshold {
                let applied = CreativeLookCatalog.forAutoApply(suggested.look)
                session.setActiveLook(applied)
                autoAppliedLookId = applied.id
                Analytics.shared.track("look_applied", props: [
                    "look_id": applied.id,
                    "source": "auto",
                    "rank": "1",
                    "auto_applied": "1",
                    "confidence": String(format: "%.2f", suggested.confidence),
                    "intensity": String(format: "%.2f", applied.resolvedIntensity),
                    "run_id": runId,
                ])
            } else {
                suggestedLook = suggested.look
            }
        }
    }

    // MARK: - Selfie-aware AO

    /// Runs `SelfieAutoPolicy` over this run's solve. AO's own look (LookSuggester)
    /// rides in `aoTargets.creativeLook` so the selfie pick inherits its intensity.
    static func selfieDecision(
        features: SceneFeatures,
        solution: SettingsSolver.Solution,
        session: CameraSession
    ) -> SelfieAutoPolicy.Decision {
        var ao = solution.phoneTargets
        if ao.creativeLook == nil {
            ao.creativeLook = LookSuggester.suggest(features: features).map {
                CreativeLookCatalog.forAutoApply($0.look)
            }
        }
        return SelfieAutoPolicy.decide(.init(
            isFrontCamera: session.isFront,
            features: features,
            aoTargets: ao,
            activeLook: session.activeCreativeLook,
            activeLookOwner: session.activeLookOwner))
    }

    /// What `applyPhoneTargets` receives for this run: AO's targets, or the selfie
    /// merge with the look stripped (set once in `publishDecision`, light not re-applied)
    /// and the preset's coach-only f-stop moved to the dials coach (no dead-end clamp).
    nonisolated static func selfieApplyTargets(
        _ decision: SelfieAutoPolicy.Decision,
        aoTargets: PhoneTargets
    ) -> (targets: PhoneTargets, apertureCoach: String?) {
        guard let choice = decision.choice else { return (aoTargets, nil) }
        var t = choice.targets
        t.creativeLook = nil
        var coach: String?
        if aoTargets.simulatedAperture == nil, let sa = t.simulatedAperture {
            t.simulatedAperture = nil
            coach = String(format: "f/%.1f guidance only — phone lens is fixed.", sa)
        }
        return (t, coach)
    }

    /// Why this run must not write custom shutter/ISO. Nil when the write
    /// is safe. Pure — unit-tested.
    nonisolated static func customExposureSkipReason(
        targets: PhoneTargets,
        eAuto: Double,
        targetEV: Double,
        aeTimedOut: Bool,
        aeOffset: Float
    ) -> String? {
        let duration = targets.exposureDurationSec
            ?? targets.shutter.flatMap { RecipeCameraMapper.parseShutter($0) }
        let iso = targets.iso.flatMap { RecipeCameraMapper.parseISO($0) }
        guard duration != nil || iso != nil else { return nil }
        if !AEConvergencePolicy.meterIsTrustworthy(timedOut: aeTimedOut, offset: aeOffset) {
            return "Light meter still settling — kept auto exposure"
        }
        if let d = duration, let i = iso,
           ExposureSafetyGuard.customExposureWouldTripGuard(
            shutterSeconds: d, iso: i, eAuto: eAuto, targetEV: targetEV) {
            return "Custom exposure would come out too dark — kept auto exposure"
        }
        return nil
    }

    // MARK: - Outcome telemetry (same run id)

    /// The 45-dim feature vector quantized to 2 decimals for telemetry.
    /// Numeric features only — Pass 1 telemetry never carries pixels.
    static func quantizedVector(_ features: SceneFeatures) -> String {
        features.featureVector().map { String(format: "%.2f", $0) }.joined(separator: ",")
    }

    static func top3Scores(_ scores: [RecipeScore]) -> String {
        scores.prefix(3)
            .map { "\($0.recipeId):\(String(format: "%.2f", $0.probability))" }
            .joined(separator: ",")
    }

    /// Thermal state at run time (additive telemetry only).
    static var thermalStateName: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    /// GPU stats provenance for the run: "metal", "cpu", or "none".
    static func gpuStatsProvenance(_ features: SceneFeatures) -> String {
        features.gpuStatsFresh ? (features.gpuStatsSource ?? "unknown") : "none"
    }

    // MARK: - Shadow Core ML scoring + selection-bias propensity

    /// Outcome of scoring one Auto Optimize tap. `servedScores` is what
    /// `RecipeDecider` sees; shadow comparison never changes the served pick
    /// unless the experimental Core ML serve toggle is on.
    struct RecipeScorePass {
        var servedScores: [RecipeScore]
        var comparison: ShadowComparison
    }

    /// JSON vs Core ML picks logged under the same `run_id`.
    struct ShadowComparison: Equatable {
        var served: String
        var shadowEnabled: Bool
        var shadowRan: Bool
        var jsonTopId: String
        var jsonTopProb: Double
        var coreMLTopId: String
        var coreMLTopProb: Double
        var agreed: Bool?
        var fallbackReason: String
        /// JSON top pick's contributing features (same list the capture
        /// metadata embeds as `topFeatures`), so the shadow event can be
        /// debugged without a saved photo.
        var jsonTopFeatures: [String] = []
        /// JSON top-1 minus top-2 probability (same value the capture
        /// metadata embeds as `top2Margin`); 0 when there is no runner-up.
        var jsonTop2Margin: Double = 0
    }

    /// Why Core ML did not run. Empty when it did.
    enum ShadowFallback {
        static let thermalCritical = "thermal_critical"
        static let shadowDisabled = "shadow_disabled"
        static let noModel = "no_model"
        static let coreMLUnavailable = "coreml_unavailable"
    }

    /// Pure gate: Core ML may run for shadow logging or for serving.
    /// Thermal `.critical` always wins.
    nonisolated static func shouldRunCoreML(
        shadowEnabled: Bool,
        serveCoreML: Bool,
        modelAvailable: Bool,
        thermalCritical: Bool
    ) -> (run: Bool, fallback: String) {
        if thermalCritical { return (false, ShadowFallback.thermalCritical) }
        if !modelAvailable { return (false, ShadowFallback.noModel) }
        if shadowEnabled || serveCoreML { return (true, "") }
        return (false, ShadowFallback.shadowDisabled)
    }

    /// Compare the two scorers' top picks. Agreement is nil when Core ML
    /// did not produce a score list.
    nonisolated static func compareShadow(
        jsonScores: [RecipeScore],
        coreMLScores: [RecipeScore]?,
        served: String,
        shadowEnabled: Bool,
        shadowRan: Bool,
        fallbackReason: String
    ) -> ShadowComparison {
        let jsonTop = jsonScores.first
        let mlTop = coreMLScores?.first
        let agreed: Bool? = {
            guard shadowRan, let jsonTop, let mlTop else { return nil }
            return jsonTop.recipeId == mlTop.recipeId
        }()
        let jsonSecond = jsonScores.dropFirst().first
        return ShadowComparison(
            served: served,
            shadowEnabled: shadowEnabled,
            shadowRan: shadowRan,
            jsonTopId: jsonTop?.recipeId ?? "",
            jsonTopProb: jsonTop?.probability ?? 0,
            coreMLTopId: mlTop?.recipeId ?? "",
            coreMLTopProb: mlTop?.probability ?? 0,
            agreed: agreed,
            fallbackReason: fallbackReason,
            jsonTopFeatures: jsonTop?.topFeatures ?? [],
            jsonTop2Margin: (jsonTop?.probability ?? 0) - (jsonSecond?.probability ?? 0))
    }

    /// Dedicated `recipe_scorer_shadow` payload — same `run_id` as start/success.
    nonisolated static func shadowTelemetryProps(
        runId: String,
        trigger: String,
        comparison: ShadowComparison
    ) -> [String: String] {
        [
            "run_id": runId,
            "trigger": trigger,
            "served_scorer": comparison.served,
            "shadow_enabled": comparison.shadowEnabled ? "1" : "0",
            "shadow_ran": comparison.shadowRan ? "1" : "0",
            "json_top_id": comparison.jsonTopId,
            "json_top_p": String(format: "%.2f", comparison.jsonTopProb),
            "json_top_features": comparison.jsonTopFeatures.joined(separator: ","),
            "json_top2_margin": String(format: "%.2f", comparison.jsonTop2Margin),
            "coreml_top_id": comparison.coreMLTopId,
            "coreml_top_p": comparison.shadowRan
                ? String(format: "%.2f", comparison.coreMLTopProb) : "",
            "shadow_agree": comparison.agreed.map { $0 ? "1" : "0" } ?? "",
            "shadow_fallback": comparison.fallbackReason,
        ]
        .merging(ScorerWeightsStore.shared.telemetryProps) { _, new in new }
    }

    /// Compact shadow fields on `auto_optimize_success` (full picks live on
    /// `recipe_scorer_shadow` so the success event stays under the 64-key cap).
    nonisolated static func shadowSuccessProps(_ comparison: ShadowComparison) -> [String: String] {
        [
            "shadow_ran": comparison.shadowRan ? "1" : "0",
            "shadow_agree": comparison.agreed.map { $0 ? "1" : "0" } ?? "",
            "shadow_fallback": comparison.fallbackReason,
        ]
        .merging(ScorerWeightsStore.shared.telemetryProps) { _, new in new }
    }

    /// Runner-up id, top-2 probabilities, and score margin for offline
    /// selection-bias correction. Always logs the scorer's second place,
    /// even when the Also-try chip is hidden (confident pick).
    nonisolated static func propensityProps(
        scores: [RecipeScore],
        decision: RecipeDecision
    ) -> [String: String] {
        let top = scores.first
        let second = scores.dropFirst().first
        let topP = top?.probability ?? decision.probability
        let secondP = second?.probability ?? 0
        let margin = topP - secondP
        let top2 = scores.prefix(2)
            .map { "\($0.recipeId):\(String(format: "%.2f", $0.probability))" }
            .joined(separator: ",")
        return [
            "also_try_id": second?.recipeId ?? "",
            "also_try_p": second.map { String(format: "%.2f", $0.probability) } ?? "",
            "also_try_shown": decision.showAlsoTry ? "1" : "0",
            "top_p": String(format: "%.2f", topP),
            "score_margin": String(format: "%.2f", margin),
            "top2": top2,
            "was_staged": decision.wasStaged ? "1" : "0",
        ]
    }

    /// Applied recipe vs the scorer's own top pick. `recipe_id` stays the
    /// applied recipe for funnel compatibility; pinned/staged runs set
    /// `was_staged=1` and `scored_recipe_id` to the JSON/Core ML top-1 so
    /// training can exclude them instead of treating the pin as the score.
    nonisolated static func recipeIdentityProps(
        appliedRecipeId: String,
        scores: [RecipeScore],
        wasStaged: Bool
    ) -> [String: String] {
        [
            "applied_recipe_id": appliedRecipeId,
            "scored_recipe_id": scores.first?.recipeId ?? "",
            "was_staged": wasStaged ? "1" : "0",
        ]
    }

    /// Also-try chip tap. `run_id` is the parent success that offered the chip.
    /// Join keys for `look_undone`: `run_id` + `recipe_id` attach the look
    /// rejection to the Auto Optimize run that applied it.
    nonisolated static func lookUndoneProps(
        lookId: String?,
        autoApplied: Bool,
        source: String,
        runId: String?,
        recipeId: String?
    ) -> [String: String] {
        var props: [String: String] = [
            "auto_applied": autoApplied ? "1" : "0",
            "rank": "1",
            "source": source,
            "run_id": runId ?? "",
            "recipe_id": recipeId ?? "",
        ]
        if let lookId, !lookId.isEmpty { props["look_id"] = lookId }
        return props
    }

    nonisolated static func alsoTryTapProps(
        recipeId: String,
        fromRecipeId: String,
        runId: String?
    ) -> [String: String] {
        [
            "recipe_id": recipeId,
            "from_recipe_id": fromRecipeId,
            "run_id": runId ?? "",
        ]
    }

    /// Score JSON always; run Core ML beside it when the shadow / serve
    /// gates allow. Serving stays JSON unless the experimental Core ML
    /// toggle is on and Core ML produced scores.
    func scoreRecipes(features: SceneFeatures, thermalCritical: Bool) -> RecipeScorePass {
        let jsonScores = jsonScorer.score(features)
        let shadowEnabled = Self.shadowCoreMLEnabled
        let serveCoreML = RecipeScorerSelector.useCoreML
        let gate = Self.shouldRunCoreML(
            shadowEnabled: shadowEnabled,
            serveCoreML: serveCoreML,
            modelAvailable: coreMLModelAvailable,
            thermalCritical: thermalCritical)

        var coreMLScores: [RecipeScore]?
        var fallback = gate.fallback
        var shadowRan = false
        var coreMLUsable = false

        if gate.run {
            let ml: RecipeScoring = coreMLScorerForTests ?? CoreMLRecipeScorer()
            if coreMLScorerForTests == nil,
               let concrete = ml as? CoreMLRecipeScorer,
               concrete.predictProbabilities(features.featureVector()) == nil {
                fallback = Self.coreMLModelBundled()
                    ? ShadowFallback.coreMLUnavailable
                    : ShadowFallback.noModel
            } else {
                coreMLScores = ml.score(features)
                coreMLUsable = !(coreMLScores?.isEmpty ?? true)
                shadowRan = shadowEnabled && coreMLUsable
                if !coreMLUsable {
                    fallback = ShadowFallback.coreMLUnavailable
                }
            }
        }

        let serveML = !thermalCritical && serveCoreML && coreMLUsable
        let servedScores = serveML ? (coreMLScores ?? jsonScores) : jsonScores
        let comparison = Self.compareShadow(
            jsonScores: jsonScores,
            coreMLScores: coreMLScores,
            served: serveML ? "coreml" : "json",
            shadowEnabled: shadowEnabled,
            shadowRan: shadowRan,
            fallbackReason: fallback)
        return RecipeScorePass(servedScores: servedScores, comparison: comparison)
    }

    /// Per-stage breakdown of the inference stage for
    /// `auto_optimize_success` / `auto_optimize_fail` (additive — the
    /// aggregate inference duration keeps riding `optimize_latency_summary`
    /// as `stage_inference_ms`, unchanged). `inference_refresh_now` says
    /// whether the run paid a synchronous `SceneSensor.refreshNow` pass or
    /// scored the cached snapshot; the four stage props carry that pass's
    /// wall times, "" for a stage that did not run (no frame pair → no
    /// optical flow; probe fallback → no GPU stats; cached path → all "").
    /// Exists so a slow first run (build 104: 19,660 ms inference with the
    /// old aggregate-only telemetry) is attributable to one stage.
    nonisolated static func inferenceStageProps(
        usedRefreshNow: Bool,
        timings: InferenceStageTimings?
    ) -> [String: String] {
        [
            "inference_refresh_now": usedRefreshNow ? "1" : "0",
            "inference_classification_ms": timings?.classificationMs.map { "\($0)" } ?? "",
            "inference_subject_detection_ms": timings?.subjectDetectionMs.map { "\($0)" } ?? "",
            "inference_optical_flow_ms": timings?.opticalFlowMs.map { "\($0)" } ?? "",
            "inference_gpu_stats_ms": timings?.gpuStatsMs.map { "\($0)" } ?? "",
        ]
    }

    /// Props for `auto_optimize_start` — the funnel's optimize-start stage.
    /// Carries the same run identity as `auto_optimize_success` (`run_id`,
    /// `parent_run_id`, `trigger`, `path`) so start → success pairs per run;
    /// anon/session ids and app_version/build ride along via `Analytics.track`.
    nonisolated static func startProps(runId: String, trigger: String, parentRunId: String?) -> [String: String] {
        [
            "run_id": runId,
            "trigger": trigger,
            "parent_run_id": parentRunId ?? "",
            "path": "local",
        ]
    }

    /// Phase 3 telemetry props for `auto_optimize_success` (additive — the
    /// caller keeps every existing key). Numeric only, never pixels; the
    /// 45-dim `featureVector()` contract is untouched.
    static func telemetryV2Props(
        features: SceneFeatures,
        solution: SettingsSolver.Solution,
        residualEV: Double?,
        verifyIterations: Int,
        lensDeviceType: String,
        readbackShutterSec: Double? = nil,
        readbackISO: Float? = nil
    ) -> [String: String] {
        AOTelemetrySerializer.readyProps(
            features: features,
            planShutterSec: solution.phoneTargets.exposureDurationSec,
            planISO: solution.phoneTargets.iso,
            planTargetEV: solution.targetEV,
            planResidualEV: solution.residualEV,
            residualEV: residualEV,
            verifyIterations: verifyIterations,
            lensDeviceType: lensDeviceType,
            readbackShutterSec: readbackShutterSec,
            readbackISO: readbackISO,
            motionFloorCapSec: solution.motionFloorCapSeconds
        )
    }

    /// After Ready, wait out the 30 s capture window: when it closes with no
    /// capture (the run id was never consumed by `takeRecentRunIdForCapture`),
    /// log `optimize_capture_abandoned` — the capture-vs-abandon outcome label.
    /// Cancelled by a newer run, `clear()`, or undo.
    private func scheduleCaptureWindowCheck(runId: String, recipeId: String) {
        captureWindowTask?.cancel()
        captureWindowTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 31_000_000_000)
            guard let self, !Task.isCancelled else { return }
            guard self.lastRunId == runId else { return } // captured or superseded
            self.lastRunId = nil // close the window
            Analytics.shared.track("optimize_capture_abandoned", props: [
                "run_id": runId,
                "recipe_id": recipeId,
                "trigger": self.lastTrigger,
            ])
        }
    }

    /// Phase 3 opt-in bracket: off the AO critical path. Arms the bracket at
    /// Ready — it fires right after the user's own capture completes
    /// (Section D; no post-Ready timer that can collide with the shutter).
    /// No-op when the toggle is off.
    private func maybeCaptureOptInBracket(
        session: CameraSession,
        runId: String,
        recipeId: String,
        features: SceneFeatures,
        coachOnly: Bool,
        solution: SettingsSolver.Solution,
        verifyResidualEV: Double?,
        lensDeviceType: String
    ) {
        // Generation-based currency: the user's capture consumes lastRunId,
        // so an id check would always fail at fire time. A newer run or
        // clear() bumps the generation and drops the armed bracket.
        let generation = runGeneration
        AOBracketCapture.shared.armBracket(
            run: AOBracketRun(
                runId: runId,
                recipeId: recipeId,
                capturedAt: Date(),
                coachOnly: coachOnly,
                features: features,
                isCurrent: { [weak self] in self?.runGeneration == generation },
                userCaptureInFlight: { [weak self] in self?.isUserCaptureInFlight ?? false },
                motionCapShutter: solution.shutterCapSeconds,
                planTargetEV: solution.targetEV,
                appliedShutterSec: appliedDialsAtReady?.shutterSec,
                appliedISO: appliedDialsAtReady?.iso,
                verifyResidualEV: verifyResidualEV,
                lensDeviceType: lensDeviceType
            )
        )
    }

    /// Returns the last run id when a photo is captured within 30 s of a
    /// successful optimize (consumed — one capture per run).
    func takeRecentRunIdForCapture() -> String? {
        guard let id = lastRunId, let at = lastRunDate,
              Date().timeIntervalSince(at) <= 30 else { return nil }
        lastRunId = nil
        return id
    }

    // MARK: - Scene-change watch (never a silent re-run)

    /// Minimum seconds between subject-change re-runs.
    static let subjectChangeCooldown: TimeInterval = 10
    /// Minimum top-recipe probability for a subject-change re-run to be worth it.
    static let subjectChangeMinProbability = 0.55

    enum SubjectChangeDecision: Equatable {
        case rerun
        case skip(reason: String)
    }

    /// Pure, testable gate for subject-area-change re-runs. A re-run pulses
    /// the preview (converge to auto, then re-lock), so it only happens when
    /// the scene would actually pick a different recipe with confidence.
    nonisolated static func subjectChangeDecision(
        now: Date, lastRunDate: Date?, isRunning: Bool,
        currentRecipeId: String?, sceneTop: RecipeScore?
    ) -> SubjectChangeDecision {
        if isRunning { return .skip(reason: "running") }
        guard currentRecipeId != nil else { return .skip(reason: "no_result") }
        if let lastRunDate, now.timeIntervalSince(lastRunDate) < subjectChangeCooldown {
            return .skip(reason: "cooldown")
        }
        guard let top = sceneTop else { return .skip(reason: "low_confidence") }
        if top.recipeId == currentRecipeId { return .skip(reason: "same_recipe") }
        if top.probability < subjectChangeMinProbability { return .skip(reason: "low_confidence") }
        return .rerun
    }

    /// Scores the current scene and decides whether a subject-area change
    /// warrants a re-run.
    func shouldRerunOnSubjectChange() async -> SubjectChangeDecision {
        let snapshot = await SceneSensor.shared.current()
        let top = servingScorer.score(snapshot.features).first
        return Self.subjectChangeDecision(
            now: Date(), lastRunDate: lastRunDate, isRunning: phase.isRunning,
            currentRecipeId: chosenRecipeId, sceneTop: top)
    }

    /// After Ready, polls the sensor every 2 s. When a *different* recipe
    /// scores ≥ 0.75 twice in a row, or the scene EV shifted by > 1.5 stops,
    /// shows "Scene changed — re-optimize?" — the user taps to re-run.
    private func startSceneChangeWatch(session: CameraSession, recipeId: String, baselineEV: Float?, generation: Int) {
        sceneWatchTask?.cancel()
        sceneWatchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var streak = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                guard self.runGeneration == generation, case .ready = self.phase else { return }
                let snapshot = await SceneSensor.shared.current()
                guard snapshot.age <= 2.0 else { continue }
                var features = snapshot.features
                features.recipeIntent = nil // scene change is about the scene, not the note
                let scores = self.servingScorer.score(features)
                if let top = scores.first, top.recipeId != recipeId, top.probability >= 0.75 {
                    streak += 1
                } else {
                    streak = 0
                }
                let evShift: Bool = {
                    guard let a = baselineEV, let b = features.sceneEV100 else { return false }
                    return abs(a - b) > 1.5
                }()
                if streak >= 2 || evShift {
                    self.sceneChangedSuggestion = "Scene changed — re-optimize?"
                    Analytics.shared.track("scene_changed_suggest", props: ["recipe_id": recipeId])
                    return
                }
            }
        }
    }

    // MARK: - Pass 2 (cloud refine, non-blocking)

    /// After Pass 1 Ready: optionally call `/api/recommend` to refine dials **within** the chosen recipe.
    /// Never blocks shutter. Soft-fails offline / 402 / errors. Applies only if still same generation + recipe.
    ///
    /// Pass 2 may change the recipe's *intent* (EV offset ±1 stop, white
    /// balance, focus, look intensity, other non-exposure targets) but NEVER
    /// applies the server's absolute shutter/ISO directly: its exposure is
    /// re-anchored to the run's metered `E_auto` (`pass2Anchor`), re-planned
    /// with the recipe's priority/cap, and verified like Pass 1.
    private func schedulePass2CloudRefine(
        session: CameraSession,
        entitlements: EntitlementsStore,
        recipe: Recipe,
        sceneNote: String,
        probeJPEG: Data?,
        generation: Int,
        wroteDials: Bool,
        pass2Anchor: Pass2ExposureAnchor?
    ) {
        guard Self.cloudRefineEnabled else {
            Analytics.shared.track("cloud_refine_skipped", props: ["reason": "disabled", "recipe_id": recipe.id])
            return
        }
        // Pass 1 already consumed the shared Free Peek unit for this tap — do not double-charge.
        // Soft-skip only on hard server 402 below; allow refine attempt after a paid Pass 1.
        cloudRefineTask?.cancel()
        let recipeId = recipe.id
        let recipeTitle = recipe.title
        let note = sceneNote
        let probe = probeJPEG
        let anchor = pass2Anchor
        let favorites = Array(entitlements.favoriteIds)
        let wasFront = session.isFront

        cloudRefineTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isCloudRefining = true
            defer {
                if self.runGeneration == generation {
                    self.isCloudRefining = false
                }
            }

            let message = """
            Pass-2 refine for Photo Recipes Auto Optimize.
            Locked recipe: "\(recipeTitle)" (id: \(recipeId)).
            Stay on this preset — refine phoneTargets (shutter/ISO/EV/WB/focus/torch/look intensity) within its dial space and coaching only. Do not switch to a different presetId.
            Sense (on-device): \(self.senseSummary ?? "n/a")
            Photographer note: \(note.isEmpty ? "(none)" : note)
            Focus on exposure triangle and technique — no beauty filters or sky replacement.
            """

            let response: RecommendResponse
            do {
                response = try await self.api.recommend(
                    message: message,
                    favorites: favorites,
                    imageJPEGData: probe
                )
            } catch is CancellationError {
                return
            } catch let APIError.paywall(_) {
                Analytics.shared.track("cloud_refine_skipped", props: [
                    "reason": "quota",
                    "recipe_id": recipeId,
                ])
                return
            } catch {
                Analytics.shared.track("cloud_refine_fail", props: [
                    "error": error.localizedDescription,
                    "recipe_id": recipeId,
                ])
                return
            }

            guard !Task.isCancelled else { return }
            guard self.runGeneration == generation else { return }
            guard self.chosenRecipeId == recipeId else { return }
            guard case .ready = self.phase else { return }
            // The camera flipped while the request was in flight: this refine
            // belongs to the other camera.
            guard session.isFront == wasFront else { return }

            // Prefer staying on Pass 1 recipe; ignore cloud preset switches.
            let cloudPresetId = response.presetId ?? response.preset?.id
            if let cloudPresetId, cloudPresetId != recipeId {
                Analytics.shared.track("cloud_refine_preset_ignored", props: [
                    "local": recipeId,
                    "cloud": cloudPresetId,
                ])
            }

            if let tw = response.teachWhy?.trimmingCharacters(in: .whitespacesAndNewlines), !tw.isEmpty {
                self.teachWhy = tw
            }
            if let reason = response.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                self.reasonNote = reason
            }
            if let tips = response.tips, !tips.isEmpty {
                self.tips = tips
            }
            if let coach = response.coachOnly {
                self.coachOnly = coach
            }
            if let pan = response.panCue {
                self.panCue = pan
            }
            if let sense = response.senseSummary, !sense.isEmpty {
                self.senseSummary = sense
            }

            if let targets = response.phoneTargets {
                let notesBefore = session.applyNotes
                // Refine dials when server allows free phoneTargets (or Pro).
                if entitlements.canApplyDials {
                    // Pass 2 intent: white balance, focus, look intensity and
                    // other non-exposure targets. The server's absolute
                    // shutter/ISO are stripped here — never applied directly.
                    _ = await session.applyPhoneTargets(Self.pass2IntentTargets(from: targets, isFrontCamera: wasFront))
                    // Pass 2 exposure: the server's exposure re-anchored to the
                    // run's metered E_auto (±1 stop), re-planned with the
                    // recipe's priority/cap, applied via the normal apply
                    // path, then verified with the plan's priority and cap.
                    if !wasFront, let plan = Self.pass2ExposurePlan(targets: targets, anchor: anchor),
                       !Task.isCancelled {
                        _ = await Self.applyPass2Exposure(
                            plan: plan,
                            priority: anchor?.priority,
                            apply: { durationSeconds, iso in
                                await session.applyPhoneTargets(PhoneTargets(
                                    exposureDurationSec: durationSeconds,
                                    iso: CameraValues.safeRoundedInt(Double(iso)).map { String($0) }))
                            },
                            verify: { targetEV, priority, shutterCapSeconds in
                                await session.verifyExposure(
                                    targetEV: targetEV,
                                    priority: priority,
                                    shutterCapSeconds: shutterCapSeconds)
                            })
                    }
                }
                // Look: auto-apply when Pass 1 left none; otherwise keep Pass 1 look.
                // A non-selfie server look never replaces this run's selfie choice.
                let selfieLookId = self.selfieAutoApplied.flatMap { $0.runId == self.lastRunId ? $0.lookId : nil }
                if let look = SelfieAutoPolicy.resolveServerLook(
                    targets.creativeLook, selfieLookId: selfieLookId, activeLook: session.activeCreativeLook,
                    isFrontCamera: wasFront) {
                    var applied = look
                    if applied.intensity == nil {
                        applied.intensity = CreativeLookCatalog.defaultIntensity
                    }
                    session.setActiveLook(applied)
                    self.suggestedLook = nil
                    Analytics.shared.track("look_applied", props: ["look_id": applied.id, "source": "cloud_refine_auto"])
                }
                session.optimizeReason = self.teachOneLiner ?? self.reasonNote
                self.advancedDiffs = self.buildAdvancedDiffs(beforeNotes: notesBefore, afterNotes: session.applyNotes, session: session)
                // Free Peek + Pro both write dials — always refresh diffs for on-finder apply burst.
                session.refreshReadouts()
                self.afterSnapshot = self.snap(session)
                self.diffs = self.buildDiffs(self.beforeSnapshot, self.afterSnapshot, session.clampMessages)
                self.diffs.append(contentsOf: self.colorGradeDiffs(session.colorGrade))
                self.agentBaseline = self.afterSnapshot
                if !self.coreDiffs.isEmpty {
                    self.applyFeedbackToken &+= 1
                }
            }

            Analytics.shared.track("cloud_refine_success", props: [
                "recipe_id": recipeId,
                "wrote": wroteDials ? "true" : "false",
            ])
        }
    }

    /// Manual Pass 2 trigger (Teach sheet). Locked to the chosen recipe.
    func runCloudRefine(session: CameraSession, entitlements: EntitlementsStore) {
        guard case .ready = phase, let id = chosenRecipeId, let recipe = BundledPresets.recipe(id: id) else { return }
        Task {
            let probe = await SceneSensor.shared.latestJPEG()
            schedulePass2CloudRefine(
                session: session,
                entitlements: entitlements,
                recipe: recipe,
                sceneNote: "",
                probeJPEG: probe,
                generation: runGeneration,
                wroteDials: entitlements.canApplyDials,
                // Manual Teach-sheet refine: no metered anchor from a run —
                // intent only (WB/focus/look), never absolute exposure.
                pass2Anchor: nil
            )
        }
    }

    func cancelPass2CloudRefine() {
        cloudRefineTask?.cancel()
        cloudRefineTask = nil
        isCloudRefining = false
    }

    // MARK: - Pass 2 exposure plumbing (Section B: planner-respecting refine)

    /// The Pass 1 exposure context carried into the Pass 2 cloud task, so the
    /// server's absolute exposure can be re-planned from the run's metered
    /// anchor — never applied directly.
    struct Pass2ExposureAnchor {
        /// Metered exposure product from the run's converged AE state.
        var eAuto: Double
        /// The recipe's exposure priority (nil → no custom exposure).
        var priority: ExposurePlanner.Priority?
        var motion: ExposurePlanner.MotionContext
        var limits: ExposurePlanner.DeviceLimits
    }

    /// Auto-scheduling gate for Pass 2. The first successful optimize stays
    /// local-only ("first_win_local"); the Settings toggle gates the rest
    /// ("disabled"); `auto_first_capture` never triggers a cloud call
    /// ("auto_first_capture"). Each skip reason fires only when actually true.
    enum CloudRefineGate: Equatable {
        case allow
        case skip(reason: String)
    }

    /// Pass 2 auto-scheduling gate. Pure — unit-tested.
    nonisolated static func cloudRefineGate(
        isFirstSuccessPending: Bool,
        cloudRefineEnabled: Bool,
        trigger: String
    ) -> CloudRefineGate {
        if isFirstSuccessPending { return .skip(reason: "first_win_local") }
        if !cloudRefineEnabled { return .skip(reason: "disabled") }
        if trigger == "auto_first_capture" { return .skip(reason: "auto_first_capture") }
        return .allow
    }

    /// The server's exposure as a delta in stops relative to the run's
    /// metered `eAuto`. Prefers the absolute shutter/ISO pair; falls back to
    /// a bare EV bias (already a relative offset). Nil when the server sent
    /// no usable exposure — an intent-only refine. Pure — unit-tested.
    nonisolated static func cloudExposureDeltaEV(targets: PhoneTargets, eAuto: Double) -> Double? {
        guard eAuto > 0 else { return nil }
        let durationSec = targets.exposureDurationSec
            ?? targets.shutter.flatMap(RecipeCameraMapper.parseShutter)
        let isoVal = targets.iso.flatMap(RecipeCameraMapper.parseISO)
        if let d = durationSec, let i = isoVal, d > 0, i > 0 {
            return log2((d * Double(i)) / eAuto)
        }
        if let evRaw = targets.ev, let ev = RecipeCameraMapper.parseEV(evRaw) {
            return Double(ev)
        }
        return nil
    }

    /// Pass 2 may move exposure at most ±1 stop from the metered anchor.
    /// Pure — unit-tested.
    nonisolated static func clampedCloudEVDelta(_ delta: Double) -> Double {
        min(max(delta, -1), 1)
    }

    /// Intent-only targets: everything the server sent except absolute
    /// exposure. Pass 2 may change white balance, focus, look intensity and
    /// other non-exposure levers — never shutter/ISO. Pure — unit-tested.
    nonisolated static func pass2IntentTargets(from targets: PhoneTargets, isFrontCamera: Bool = false) -> PhoneTargets {
        var t = targets
        t.shutter = nil
        t.exposureDurationSec = nil
        t.iso = nil
        t.ev = nil
        if isFrontCamera {
            // P0 (build 78): on the front camera Pass 1 (selfie policy) is final.
            // A late server refine must not lock focus, zoom, switch lenses, fire
            // the flash/torch or re-grade the look — only WB / boost-type intent.
            t.flash = nil
            t.torch = nil
            t.zoom = nil
            t.cameraDevice = nil
            t.focusMode = nil
            t.focusPoint = nil
            t.lensPosition = nil
            t.creativeLook = nil
            t.bracket = nil
            t.monitorSubjectAreaChange = nil
            t.frameRate = nil
            t.preferFormatHint = nil
        }
        return t
    }

    /// The Pass 2 exposure plan: the server's exposure as a ±1-stop-clamped
    /// delta vs the run's `E_auto`, re-run through `ExposurePlanner` with the
    /// recipe's priority/cap. Nil when the server sent no exposure or the
    /// anchor allows no custom exposure — Pass 2 then changes intent only.
    /// Pure — unit-tested.
    nonisolated static func pass2ExposurePlan(
        targets: PhoneTargets,
        anchor: Pass2ExposureAnchor?
    ) -> ExposurePlanner.Plan? {
        guard let anchor, anchor.eAuto > 0, let priority = anchor.priority else { return nil }
        if case .systemAuto = priority { return nil }
        guard let delta = cloudExposureDeltaEV(targets: targets, eAuto: anchor.eAuto) else { return nil }
        return ExposurePlanner.plan(
            eAuto: anchor.eAuto,
            targetEV: clampedCloudEVDelta(delta),
            priority: priority,
            motion: anchor.motion,
            limits: anchor.limits)
    }

    /// Pass 2 closed loop: apply the planner's shutter/ISO via the normal
    /// apply path, then verify with the plan's priority and cap. The
    /// apply/verify closures are the test seam — production passes
    /// `applyPhoneTargets` / `verifyExposure`; tests pass spies. Returns the
    /// verify result (nil when the plan needs no custom exposure, or the task
    /// was cancelled before verify).
    nonisolated static func applyPass2Exposure(
        plan: ExposurePlanner.Plan,
        priority: ExposurePlanner.Priority?,
        apply: @MainActor (Double, Float) async -> Bool,
        verify: @MainActor (Double, ExposurePlanner.Priority?, Double?) async -> CameraSession.ExposureVerifyResult
    ) async -> CameraSession.ExposureVerifyResult? {
        guard plan.useCustomExposure else { return nil }
        _ = await apply(plan.shutterSeconds, plan.iso)
        guard !Task.isCancelled else { return nil }
        return await verify(plan.targetEV, priority, plan.shutterCapSeconds)
    }

    // MARK: - Snapshots & diffs

    /// Snapshot of the CURRENT device readouts (post-verify read-back).
    private func snap(_ session: CameraSession) -> SettingsSnapshot {
        SettingsSnapshot(
            mode: session.captureMode.shortLabel,
            aperture: session.apertureGuidance,
            shutter: RecipeCameraMapper.formatShutter(session.exposureSeconds),
            iso: RecipeCameraMapper.formatISO(session.iso),
            ev: String(format: "%+.1f", session.evBias),
            wb: session.whiteBalanceLocked ? "Locked" : "Auto",
            focus: session.focusLocked ? "Locked" : "Cont."
        )
    }

    /// Coach-only snapshot: what the solver WOULD apply (free tier, dials locked).
    private func recommendedSnapshot(from solution: SettingsSolver.Solution, session: CameraSession) -> SettingsSnapshot {
        let t = solution.phoneTargets
        let shutter = t.exposureDurationSec.map { RecipeCameraMapper.formatShutter($0) } ?? t.shutter ?? "—"
        let focus: String = {
            switch t.focusMode {
            case "locked"?: return "Locked"
            case "continuous"?: return "Cont."
            default: return "Auto"
            }
        }()
        return SettingsSnapshot(
            mode: session.captureMode.shortLabel,
            aperture: solution.apertureGuidance ?? session.apertureGuidance,
            shutter: shutter,
            iso: t.iso ?? "—",
            ev: t.ev ?? "0",
            wb: session.whiteBalanceLocked ? "Locked" : "Auto",
            focus: focus
        )
    }

    private func buildDiffs(_ before: SettingsSnapshot?, _ after: SettingsSnapshot?, _ clamps: [String]) -> [DiffLine] {
        guard let before, let after else { return [] }
        var lines: [DiffLine] = []
        func add(_ label: String, _ b: String, _ a: String, clampedHint: String? = nil) {
            guard b != a else { return }
            let clamped = clampedHint.map { h in clamps.contains { $0.lowercased().contains(h) } } ?? false
            lines.append(.init(label: label, before: b, after: a, clamped: clamped, tier: .core))
        }
        add("MODE", before.mode, after.mode)
        add("f", before.aperture ?? "—", after.aperture ?? "—", clampedHint: "aperture")
        add("Shutter", before.shutter, after.shutter, clampedHint: "shutter")
        add("ISO", before.iso, after.iso, clampedHint: "iso")
        add("EV", before.ev, after.ev)
        add("WB", before.wb, after.wb)
        add("Focus", before.focus, after.focus)
        return lines
    }

    /// HSL rows for Teach and the finder burst. Unchanged channels stay off the list.
    private func colorGradeDiffs(_ grade: ColorGrade) -> [DiffLine] {
        CameraFinderReadout.colorGradeDiffs(grade)
    }

    static func colorGradeTelemetryProps(_ grade: ColorGrade) -> [String: String] {
        [
            "hsl_hue": String(format: "%+.1f", grade.hueDegrees),
            "hsl_saturation": String(format: "%.2f", grade.saturation),
            "hsl_luminosity": String(format: "%+.2f", grade.luminosity),
        ]
    }

    private func buildAdvancedDiffs(beforeNotes: [String], afterNotes: [String], session: CameraSession) -> [DiffLine] {
        let added = afterNotes.filter { !beforeNotes.contains($0) }
        var lines: [DiffLine] = []
        for note in added {
            let lower = note.lowercased()
            if lower.contains("look") { continue } // Look has its own Teach section
            let label: String = {
                if lower.contains("torch") { return "Torch" }
                if lower.contains("flash") { return "Flash" }
                if lower.contains("low-light") || lower.contains("low light") { return "Low-light" }
                if lower.contains("hdr") { return "Video HDR" }
                if lower.contains("zoom") { return "Zoom" }
                if lower.contains("lens") { return "Lens" }
                if lower.contains("bracket") { return "Bracket" }
                if lower.contains("frame") || lower.contains("fps") { return "FPS" }
                if lower.contains("wb") || lower.contains("white") { return "WB" }
                return "Advanced"
            }()
            lines.append(.init(label: label, before: "—", after: note, clamped: false, tier: .advanced))
        }
        if session.torchOn {
            lines.append(.init(label: "Torch", before: "Off", after: "On", clamped: false, tier: .advanced))
        }
        if session.lowLightBoostOn {
            lines.append(.init(label: "Low-light", before: "Off", after: "On", clamped: false, tier: .advanced))
        }
        var seen = Set<String>()
        var deduped: [DiffLine] = []
        for line in lines.reversed() {
            if seen.insert(line.label).inserted { deduped.append(line) }
        }
        return deduped.reversed()
    }

    /// Read-back-based advanced diffs (Pass 1): torch / low-light boost / HDR / zoom actually on.
    private func buildAdvancedDiffs(session: CameraSession) -> [DiffLine] {
        var lines: [DiffLine] = []
        if session.torchOn {
            lines.append(.init(label: "Torch", before: "Off", after: "On", clamped: false, tier: .advanced))
        }
        if session.lowLightBoostOn {
            lines.append(.init(label: "Low-light", before: "Off", after: "On", clamped: false, tier: .advanced))
        }
        if session.videoHDROn {
            lines.append(.init(label: "Video HDR", before: "Off", after: "On", clamped: false, tier: .advanced))
        }
        return lines
    }

    // MARK: - Nested types

    struct SettingsSnapshot: Equatable {
        var mode: String
        var aperture: String?
        var shutter: String
        var iso: String
        var ev: String
        var wb: String
        var focus: String
    }

    struct DiffLine: Equatable, Identifiable {
        var id: String { label }
        var label: String
        var before: String
        var after: String
        var clamped: Bool
        /// Tier: core (always chips) vs advanced (Teach / More changes)
        var tier: Tier = .core
        enum Tier: String, Equatable { case core, advanced }
    }
}
