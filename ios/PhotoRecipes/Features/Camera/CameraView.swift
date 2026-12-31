import SwiftUI
import UIKit
import AVFoundation

struct CameraView: View {
    @EnvironmentObject private var entitlements: EntitlementsStore
    @EnvironmentObject private var router: CameraRouter
    @EnvironmentObject private var workspace: CameraWorkspace
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    private var session: CameraSession { workspace.session }
    private var optimizer: AutoOptimizeController { workspace.optimizer }
    private var voice: VoiceCaptureController { workspace.voice }
    private var horizon: HorizonMonitor { workspace.horizon }
    /// Opt-in bracket capture progress — shows the "Saving improvement data…" chip.
    @ObservedObject private var bracketCapture = AOBracketCapture.shared
    /// Vision warmup progress — while the once-per-process warmup runs, the
    /// caption under the Auto Optimize CTA reads "Warming up… N%".
    @ObservedObject private var warmupProgress = VisionWarmupProgress.shared

    /// Snapshot of workspace.sceneNote when dictation starts — partials replace utterance, not append.
    @State private var voiceDictationBase = ""
    @State private var isDescribingScene = false
    @State private var showMicDenied = false
    @State private var describeTask: Task<Void, Never>?
    @State private var lastSceneDescribeAt: Date?
    /// In-flight voice → Recommend/AO; each new endpointed utterance cancels & replaces.
    @State private var voiceIntentTask: Task<Void, Never>?

    @State private var showTeach = false
    @State private var showRecipePicker = false
    @State private var showOverflow = false
    @State private var showClearConfirm = false
    // Chrome revamp: slide-out controls drawer (replaces the old dials sheet).
    @State private var drawerLookIntensity: Double = CreativeLookCatalog.defaultIntensity
    /// Measured height of the top chrome (flash row + status + look chip) from the
    /// screen top, so the side drawer starts below the look chip.
    @State private var measuredTopChromeH: CGFloat = 0
    /// Measured height of the bottom chrome (scene, banners, shutter, Photo/Video)
    /// so tap-to-focus and the look rail stay out of those controls.
    @State private var measuredBottomChromeH: CGFloat = 0
    // Last captured photo for the finder thumbnail.
    @State private var showLastPhoto = false
    /// Set by the last-photo viewer so the Edit tab opens after that cover finishes dismissing.
    @State private var openEditorAfterViewer = false
    @State private var isCapturing = false
    /// In-flight video stop + Photos save. A second Stop / background waits
    /// on this task instead of starting another `stopRecording`.
    @State private var videoSaveTask: Task<Void, Never>?
    @State private var captureError: String?
    @State private var showCoachMarks = false
    @State private var coachStep = 0
    @State private var lookToast: String?
    /// Top-chrome toast for flash / flip (short-lived).
    @State private var chromeToast: String?
    /// Bumped by "Reset camera": a Recommend already in flight must not apply
    /// its recipe/look afterwards.
    @State private var recommendEpoch = 0
    /// Transient "Camera reset" — replaces the primary status for ~1.5 s.
    @State private var resetStatusVisible = false
    @State private var resetStatusTask: Task<Void, Never>?
    @State private var chromeToastTask: Task<Void, Never>?
    /// On-finder AO apply burst (dial deltas) — collapses into BeforeAfterChip.
    @State private var showApplyBurst = false
    @State private var applyBurstTask: Task<Void, Never>?
    /// Transient applied moment (edge glow / face bracket / selfie pill) — see AppliedFeedback.swift.
    @State private var appliedFeedback: AppliedFeedbackState?
    @State private var appliedFeedbackPillVisible = false
    @State private var appliedFeedbackTask: Task<Void, Never>?
    /// Selfie moment plays once per AO run (Pass 2 re-bumps applyFeedbackToken).
    @State private var lastSelfieFeedbackRunId: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Viewfinder-native still-capture feedback (flash / freeze / Saved chip).
    @State private var showCaptureFlash = false
    @State private var captureFreezeImage: UIImage?
    @State private var showSavedChip = false
    @State private var shutterPressScale: CGFloat = 1.0
    @State private var captureFeedbackTask: Task<Void, Never>?
    @State private var savedChipTask: Task<Void, Never>?

    /// Scene TextField focus + keyboard avoidance (full-bleed finder ignores safe area).
    @FocusState private var sceneFieldFocused: Bool
    @State private var keyboardHeight: CGFloat = 0
    /// True from keyboard show until hide. Combined with field focus so the look
    /// rail stays hidden even if one of the two signals lags.
    @State private var keyboardVisible = false
    /// UIKit editing notifications. The vertical scene field is a UITextView, and
    /// this stays true even if FocusState or keyboard-frame updates lag.
    @State private var sceneFieldEditing = false
    /// Latched while the scene keyboard is up. A zero-overlap frame change must
    /// not clear this while the keys are still on screen.
    @State private var sceneKeyboardLatched = false
    /// Finder size from the preview reader. Chrome is laid out from this so it
    /// can redraw when mode or keyboard state changes.
    @State private var finderSize: CGSize = .zero

    /// Recommend state — the finder button is removed; /api/recommend stays wired
    /// for Ask (··· → Coach) and voice flows, which drive runRecommend() directly.
    @State private var isRecommending = false
    @State private var recommendResult: RecommendResponse?
    @State private var recommendError: String?
    @State private var showRecommendResult = false
    /// Live SSE status.message / phase copy shown in finder chrome while streaming.
    @State private var recommendStreamStatus: String?
    @State private var recommendStreamPhase: String?

    /// Press-and-hold compare: preview shows the unstyled original while true.
    @State private var comparingOriginal = false
    /// Zoom at the start of a live-finder pinch. Nil when no pinch is active.
    @State private var pinchBaseZoom: Double?
    @State private var isPinchingZoom = false
    /// Drop the tap-to-focus that often lands as a pinch lifts.
    @State private var suppressFocusTapUntil: Date?
    /// Post-save celebration ("Try another photo" + reminder offer).
    @State private var postSaveCard: PostSaveCard.Model?
    /// onAppear/onDisappear-tracked: the TabView keeps this view alive (and
    /// its scenePhase observer firing) while other tabs are on screen.
    @State private var isCameraOnScreen = false
    /// Workstream A treatment: pre-capture guidance card visibility.
    @State private var showFirstPhotoGuidance = false
    /// Run id for which `capture_ready_view` was already emitted (dedupe).
    @State private var captureReadyEmittedForRun: String?

    var body: some View {
        cameraRoot
        .task {
            isCameraOnScreen = true
            await session.checkAuth()
            if session.auth == .authorized,
               CameraLifecyclePolicy.Phase(scenePhase) != .background {
                await startCameraPipeline()
                await maybeOfferPreCaptureGuidance()
            }
            applyStagingIfNeeded()
            if CameraCoachMarksStore.shouldShow {
                coachStep = 0
                showCoachMarks = true
            }
        }
        .onChange(of: router.stagedRecipeId) { _, _ in applyStagingIfNeeded() }
        .onChange(of: session.recipeNotice) { old, notice in
            if let notice {
                presentChromeToast(notice, seconds: 5)
            } else if let old, chromeToast == old {
                // The recipe is gone. Any other toast stays.
                chromeToastTask?.cancel()
                withAnimation(.easeIn(duration: 0.2)) { chromeToast = nil }
            }
        }
        .onChange(of: optimizer.phase) { _, phase in
            if case .ready = phase, FeatureFlags().captureReadyUIEnabled,
               let runId = optimizer.lastRunId, captureReadyEmittedForRun != runId {
                captureReadyEmittedForRun = runId
                Analytics.shared.track("capture_ready_view", props: ["run_id": runId])
            }
        }
        .onChange(of: router.pendingAutoOptimize) { _, pending in
            if pending { Task { await consumePendingAutoOptimizeIfNeeded() } }
        }
        .onAppear {
            isCameraOnScreen = true
            workspace.finderMediaMode = session.mediaMode
            Analytics.shared.track("camera_open", props: ["source": "camera_tab"])
            describeTask?.cancel()
            describeTask = Task { await refreshSceneFromViewfinder() }
            Task { await consumePendingAutoOptimizeIfNeeded() }
            if CameraCoachMarksStore.shouldShow {
                coachStep = 0
                showCoachMarks = true
            }
        }
        .alert("Microphone is off", isPresented: $showMicDenied) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("Type instead", role: .cancel) {}
        } message: {
            Text("Enable the microphone to dictate a scene for Auto Optimize.")
        }

        .onChange(of: session.subjectAreaChangeToken) { _, token in
            guard token > 0, canOptimize else { return }
            // monitorSubjectAreaChange → debounced re-run of Auto Optimize,
            // gated: a re-run pulses the preview (converge, then re-lock),
            // so it only fires when the scene would actually change recipes.
            Task {
                switch await optimizer.shouldRerunOnSubjectChange() {
                case .rerun: await runOptimize(trigger: "subject_change")
                case .skip(let reason):
                    Analytics.shared.track("ao_subject_change_skipped", props: ["reason": reason])
                }
            }
        }

        .onChange(of: voice.phase) { _, phase in
            switch phase {
            case .error:
                if voice.permission == .denied { showMicDenied = true }
            default:
                break
            }
        }
        .onDisappear {
            isCameraOnScreen = false
            chromeToastTask?.cancel()
            resetStatusTask?.cancel()
            resetStatusVisible = false
            applyBurstTask?.cancel()
            appliedFeedbackTask?.cancel()
            appliedFeedback = nil
            appliedFeedbackPillVisible = false
            captureFeedbackTask?.cancel()
            savedChipTask?.cancel()
            pauseCameraPipeline()
        }
        // Camera + mic must not outlive the foreground (TF 74: camera stayed on
        // in the background). Background → stop capture on its queue, stop the
        // mic and release the audio session; `.inactive` (Control Center pull,
        // app-switcher first frame) keeps the preview; back to `.active` on the
        // Camera tab → restart (idempotent, no prompt). See CameraLifecyclePolicy.
        .onChange(of: scenePhase) { _, newPhase in
            handleScenePhase(CameraLifecyclePolicy.Phase(newPhase))
        }
        .onChange(of: sceneFieldFocused) { _, focused in
            if focused {
                sceneFieldEditing = true
                sceneKeyboardLatched = true
            } else if !keyboardVisible {
                sceneFieldEditing = false
                sceneKeyboardLatched = false
            }
        }
        .onChange(of: session.mediaMode) { _, mode in
            workspace.finderMediaMode = mode
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            // Keep video-output frames upright for Vision when the interface rotates.
            session.updateVideoOutputOrientation()
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    dismissSceneKeyboard()
                }
                .fontWeight(.semibold)
                .accessibilityLabel("Done")
                .accessibilityHint("Dismisses the keyboard and shows the look buttons")
                .accessibilityIdentifier("camera.sceneKeyboard.done")
            }
        }
        .sheet(isPresented: $showTeach) {
            TeachModeSheet(
                recipeTitle: Recipe.chromeTitle(forStoredTitle: optimizer.chosenRecipeTitle ?? session.appliedRecipeTitle, id: optimizer.chosenRecipeId ?? session.appliedRecipeId),
                oneLiner: optimizer.teachOneLiner,
                tips: optimizer.tips,
                diffs: optimizer.coreDiffs,
                advancedDiffs: optimizer.advancedDiffs,
                verifyWarning: optimizer.verifyWarning,
                coachOnly: optimizer.coachOnly,
                activeLook: session.activeCreativeLook,
                onReoptimizeSubject: {
                    showTeach = false
                    Task { await runOptimize(trigger: "teach") }
                },
                onDone: { showTeach = false }
            )
            .environmentObject(entitlements)
        }
        .sheet(isPresented: $showRecipePicker) {
            RecipePickerSheet { recipe in
                showRecipePicker = false
                Task { @MainActor in _ = await session.apply(recipe: recipe) }
            }
        }
        .sheet(isPresented: $showOverflow) {
            CameraOverflowSheet(
                showGrid: Binding(
                    get: { session.showGrid },
                    set: { session.showGrid = $0 }
                ),
                canTeach: optimizer.phase == .ready || optimizer.teachOneLiner != nil,
                recommendDisabled: isRecommending || optimizer.phase.isRunning,
                isRecommending: isRecommending,
                isOptimizing: optimizer.phase.isRunning,
                canUndo: undoOptimizeAvailable,
                onEdit: {
                    showOverflow = false
                    router.openEditTab()
                },
                onLibrary: {
                    showOverflow = false
                    router.selectedTab = .library
                },
                onCoach: {
                    showOverflow = false
                    router.selectedTab = .ask
                },
                onSettings: {
                    showOverflow = false
                    router.selectedTab = .settings
                },
                onDials: {
                    showOverflow = false
                    openControlsDrawer(tab: .core)
                },
                onTeach: {
                    showOverflow = false
                    showTeach = true
                },
                onRecipes: {
                    showOverflow = false
                    showRecipePicker = true
                },
                onRecommend: {
                    showOverflow = false
                    Task { await runRecommend() }
                },
                onAutoOptimize: {
                    showOverflow = false
                    Task { await runOptimize(trigger: "manual") }
                },
                onUndo: {
                    showOverflow = false
                    undoOptimize()
                },
                onVoice: {
                    showOverflow = false
                    voice.toggle(
                        onPartial: { applyCameraVoicePartial($0) },
                        onTranscript: { applyCameraVoiceFinal($0) }
                    )
                },
                onRefreshScene: {
                    showOverflow = false
                    Task { await refreshSceneFromViewfinder(auto: false) }
                },
                onClearRecipe: session.appliedRecipeTitle == nil ? nil : {
                    showOverflow = false
                    showClearConfirm = true
                },
                onResetCamera: {
                    showOverflow = false
                    resetCamera(source: "overflow")
                }
            )
            .presentationDetents([.medium])
        }
        .confirmationDialog("Remove recipe from this session?", isPresented: $showClearConfirm) {
            Button("Remove", role: .destructive) {
                session.clearRecipe()
                optimizer.clear()
            }
            Button("Keep", role: .cancel) {}
        }
        .sheet(isPresented: $showRecommendResult) {
            CameraRecommendResultSheet(
                result: recommendResult,
                errorText: recommendError,
                isLoading: isRecommending,
                statusMessage: recommendStreamStatus,
                onApply: { recipe in
                    showRecommendResult = false
                    applyRecommendToCamera(recipe: recipe, response: recommendResult)
                },
                onDismiss: {
                    showRecommendResult = false
                    recommendResult = nil
                    recommendError = nil
                },
                onUpgrade: {
                    showRecommendResult = false
                    entitlements.presentHardPaywall(trigger: "recommend_upgrade", force: true)
                }
            )
            .environmentObject(entitlements)
            .environmentObject(router)
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $showLastPhoto, onDismiss: {
            if openEditorAfterViewer {
                openEditorAfterViewer = false
                if let jpeg = workspace.lastCaptureJPEG,
                   PostCaptureEditPolicy.canOpenPhotoEditor(latestCaptureIsVideo: workspace.lastCaptureIsVideo, jpeg: jpeg) {
                    router.openPhotoEditor(jpeg: jpeg)
                }
            }
        }) {
            if let img = workspace.lastCaptureImage {
                LastPhotoViewer(
                    image: img,
                    canEdit: PostCaptureEditPolicy.canOpenPhotoEditor(latestCaptureIsVideo: workspace.lastCaptureIsVideo, jpeg: workspace.lastCaptureJPEG)
                ) {
                    openEditorAfterViewer = true
                    showLastPhoto = false
                }
            }
        }
    }

    private var cameraRoot: some View {
        GeometryReader { geo in
            cameraRootStack(size: geo.size)
        }
        .ignoresSafeArea()
    }

    private func cameraRootStack(size: CGSize) -> some View {
        let innerSplit = DuoLayoutPolicy.usesInnerSplit(horizontalSizeClass: horizontalSizeClass)
        return ZStack {
            AppTheme.bg.ignoresSafeArea()
            KeyboardChromeObserver(
                onKeyboard: { height, visible in
                    withAnimation(.easeOut(duration: 0.22)) {
                        if visible {
                            keyboardHeight = max(height, keyboardHeight)
                            keyboardVisible = true
                            sceneKeyboardLatched = true
                        } else {
                            keyboardHeight = 0
                            keyboardVisible = false
                            sceneKeyboardLatched = false
                            sceneFieldEditing = false
                        }
                    }
                },
                onEditing: { editing in
                    if editing {
                        sceneFieldEditing = true
                        sceneKeyboardLatched = true
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            switch session.auth {
            case .authorized:
                if innerSplit {
                    HStack(spacing: 0) {
                        ZStack {
                            viewfinder
                            viewfinderChromeHost
                        }
                        .frame(width: DuoLayoutPolicy.previewColumnWidth(totalWidth: size.width))
                        DuoCameraInspector(
                            session: session,
                            optimizer: optimizer,
                            workspace: workspace,
                            lookIntensity: $drawerLookIntensity,
                            onPickRecipe: { recipe in
                                Task { @MainActor in _ = await session.apply(recipe: recipe) }
                            },
                            onLookApplied: { look in
                                Analytics.shared.track("look_applied", props: ["look_id": look.id, "source": "duo_inspector"])
                            },
                            onOptimize: {
                                Task { await runOptimize(trigger: "manual") }
                            }
                        )
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    ZStack {
                        viewfinder
                        viewfinderChromeHost
                    }
                }
            case .notDetermined:
                permissionCover(
                    title: "Camera access",
                    body: "ProTune AI Camera needs the camera to apply field recipes to live capture.",
                    primary: "Continue",
                    primaryAction: {
                        Task {
                            await session.checkAuth()
                            if session.auth == .authorized {
                                await startCameraPipeline()
                            }
                        }
                    },
                    secondary: "Not now",
                    secondaryAction: { router.selectedTab = .library }
                )
            case .denied, .restricted:
                permissionCover(
                    title: "Camera is off",
                    body: "Enable camera in Settings to shoot with recipes.",
                    primary: "Open Settings",
                    primaryAction: {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    },
                    secondary: "Browse recipes",
                    secondaryAction: { router.selectedTab = .library }
                )
            }
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: - Full-bleed viewfinder

    private var viewfinder: some View {
        GeometryReader { geo in
            finderLayers(size: geo.size)
        }
        .ignoresSafeArea()
    }

    /// Preview stays in the reader. Chrome is a sibling so Photo/Video and the
    /// keyboard can redraw the shutter and rail without rebuilding the preview.
    private var viewfinderChromeHost: some View {
        let size = finderSize.width > 0 ? finderSize : UIScreen.main.bounds.size
        let safe = Self.keyWindowSafeAreaInsets()
        let safeTop = safe.top
        let safeBottom = safe.bottom
        let compact = isCompactChrome(width: size.width, height: size.height)
        let bottomScrim = FinderChromeLayout.bottomChromeHeight(
            measured: measuredBottomChromeH,
            fallback: (compact ? 112 : 136) + safeBottom
        )
        let topChromeH = FinderChromeLayout.topChromeHeight(
            measured: measuredTopChromeH,
            fallback: (compact ? 56 : 64) + safeTop
        )
        return ZStack {
            finderChromeLayer(size: size, topChromeH: topChromeH, bottomScrim: bottomScrim, safeTop: safeTop, safeBottom: safeBottom, compact: compact, mediaMode: workspace.finderMediaMode, keyboardLatched: sceneKeyboardLatched, keyboardHeight: keyboardHeight)
            finderTransientLayer(size: size, bottomScrim: bottomScrim, safeBottom: safeBottom, keyboardHeight: keyboardHeight)
        }
        .ignoresSafeArea()
    }

    /// Split out of `viewfinder` so the compiler can type-check the finder stack.
    private func finderLayers(size: CGSize) -> some View {
            // Preview ignores safe area (full-bleed). GeometryReader does too, so
            // geo.safeAreaInsets is typically zero — read the key window instead.
            let safe = Self.keyWindowSafeAreaInsets()
            let safeTop = safe.top
            let safeBottom = safe.bottom
            let compact = isCompactChrome(width: size.width, height: size.height)
            let bottomScrimFallback: CGFloat = (compact ? 112 : 136) + safeBottom
            let topChromeFallback: CGFloat = (compact ? 56 : 64) + safeTop
            let bottomScrim = FinderChromeLayout.bottomChromeHeight(
                measured: measuredBottomChromeH,
                fallback: bottomScrimFallback
            )
            let topChromeH = FinderChromeLayout.topChromeHeight(
                measured: measuredTopChromeH,
                fallback: topChromeFallback
            )
            return ZStack {
                finderPreviewLayer(size: size, topChromeH: topChromeH, bottomScrim: bottomScrim, safeTop: safeTop, safeBottom: safeBottom, compact: compact)
                    .onAppear { finderSize = size }
                    .onChange(of: size) { _, newSize in finderSize = newSize }
            }
            .onChange(of: optimizer.applyFeedbackToken) { _, token in
                guard token > 0 else { return }
                // Selfie-aware AO: the selfie moment *replaces* the dial burst for this
                // run (one primary status, Build 28) — once per run id.
                if let applied = optimizer.selfieAutoApplied,
                   applied.runId != lastSelfieFeedbackRunId {
                    lastSelfieFeedbackRunId = applied.runId
                    presentAppliedFeedback(AppliedFeedbackState(
                        kind: .selfie(lookId: applied.lookId, reason: applied.reason),
                        faceBox: applied.faceBox,
                        reduceMotion: reduceMotion
                    ))
                    return
                }
                if !optimizer.coreDiffs.isEmpty {
                    presentApplyBurst()
                    presentAppliedFeedback(AppliedFeedbackState(kind: .optimize, reduceMotion: reduceMotion))
                } else if let title = Recipe.chromeTitle(
                    forStoredTitle: optimizer.chosenRecipeTitle ?? session.appliedRecipeTitle,
                    id: optimizer.chosenRecipeId ?? session.appliedRecipeId
                ) {
                    // Empty dial deltas — still confirm Apply so Optimize never feels silent.
                    presentChromeToast("Ready · \(title)")
                }
            }
    }


    private func finderPreviewLayer(size: CGSize, topChromeH: CGFloat, bottomScrim: CGFloat, safeTop: CGFloat, safeBottom: CGFloat, compact: Bool) -> some View {
        ZStack {

        CameraPreviewView(
            session: session.session,
            previewLUTId: comparingOriginal ? nil : session.previewLUTId,
            creativeLook: comparingOriginal ? nil : session.activeCreativeLook,
            livePreview: session.livePreview,
            showsOriginal: comparingOriginal,
            onPreviewLayer: { layer in
                // UI → device point-of-interest conversion for tap-to-focus
                // and Auto Optimize's Vision → device path. Also re-applies
                // the video-output rotation now the session is streaming.
                session.devicePointConverter = PreviewLayerDevicePointConverter(layer: layer)
                session.updateVideoOutputOrientation()
            }
        )
            .ignoresSafeArea()
            .simultaneousGesture(finderPinchZoom)
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    handleFinderTap(
                        at: value.location,
                        size: size,
                        topChromeH: topChromeH,
                        bottomScrim: bottomScrim,
                        safeBottom: safeBottom
                    )
                }
            )
            .accessibilityHint("Pinch to zoom the live camera")

        if session.showGrid {
            ruleOfThirds.allowsHitTesting(false)
        }

        if let pt = session.focusPoint {
            RoundedRectangle(cornerRadius: 4)
                .stroke(session.focusLocked ? AppTheme.aeLock : Color.white, lineWidth: 1.5)
                .frame(width: 64, height: 64)
                .position(x: pt.x * size.width, y: pt.y * size.height)
                .allowsHitTesting(false)
        }

        if CameraZoomPolicy.showsReadout(zoom: session.zoomFactor, isPinching: isPinchingZoom) {
            zoomReadout(bottomInset: bottomScrim)
                .allowsHitTesting(false)
                .zIndex(8)
        }

        if showsPanCues, let cue = activePanCue {
            ViewfinderPanCuesView(
                cue: cue,
                bottomInset: bottomScrim + 24,
                topInset: (compact ? 52 : 64) + safeTop
            )
            .allowsHitTesting(false)
        }

        // Transient applied moment: warm edge glow (+ face bracket on a selfie
        // AO). Under the chrome, never hit-testable, gone in ≤ 2 s.
        if let feedback = appliedFeedback {
            AppliedFeedbackOverlay(
                state: feedback,
                bracketRect: AppliedFeedbackState.bracketRect(
                    faceBox: feedback.showsBracket ? feedback.faceBox : nil,
                    in: size,
                    // Below the measured top chrome (status + look chip), like the drawer.
                    topInset: SideChromeLayout.topInset(
                        fixedTopChrome: topChromeH,
                        measuredTopChrome: measuredTopChromeH
                    ),
                    bottomInset: bottomScrim,
                    drawerOpen: workspace.showControlsDrawer
                )
            )
            .transition(.opacity)
            .zIndex(9)
        }

        }
    }

    private func finderChromeLayer(size: CGSize, topChromeH: CGFloat, bottomScrim: CGFloat, safeTop: CGFloat, safeBottom: CGFloat, compact: Bool, mediaMode: MediaMode, keyboardLatched: Bool, keyboardHeight: CGFloat) -> some View {
        ZStack {
        VStack(spacing: 0) {
            topOverlay(compact: compact, width: size.width, topSafeInset: safeTop, mediaMode: mediaMode)
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: TopChromeHeightKey.self, value: g.size.height)
                    }
                )
                .zIndex(12)
            Spacer(minLength: 0)
                // Tap empty finder to dismiss Scene keyboard. Pinch
                // lives here too: this spacer sits above the preview,
                // so a two-finger zoom on the open finder lands on it.
                .contentShape(Rectangle())
                .onTapGesture { dismissSceneKeyboard() }
                .simultaneousGesture(finderPinchZoom)
        }
        .zIndex(10)
        .onPreferenceChange(TopChromeHeightKey.self) { h in
            // Ignore sub-point jitter so the drawer doesn't relayout every frame.
            if abs(h - measuredTopChromeH) >= 1 { measuredTopChromeH = h }
        }

        // Side chrome: controls drawer (left) + filter rail (right),
        // between the top/bottom chrome and the capture feedback.
        // Inner Duo keeps those tools in the inspector so the finder stays clear.
        if !DuoLayoutPolicy.usesInnerSplit(horizontalSizeClass: horizontalSizeClass) {
            sideChrome(
                compact: compact,
                screenWidth: size.width,
                topInset: SideChromeLayout.topInset(
                    fixedTopChrome: topChromeH,
                    measuredTopChrome: measuredTopChromeH
                ),
                bottomInset: bottomScrim + keyboardLift(
                    safeBottom: safeBottom,
                    keyboardHeight: keyboardHeight,
                    keyboardLatched: keyboardLatched
                ),
                keyboardLatched: keyboardLatched
            )
            .zIndex(11)
        }

        // Bottom chrome sits above the look rail so a rail button cannot
        // steal the Video tap. Photo/Video stays in this stack, above
        // any capture-error line, so the error is never covered.
        VStack(spacing: 0) {
            Spacer(minLength: 0)
                .allowsHitTesting(false)
            bottomOverlay(
                compact: compact,
                width: size.width,
                bottomSafeInset: safeBottom,
                mediaMode: mediaMode
            )
            .background(
                GeometryReader { g in
                    Color.clear.preference(key: BottomChromeHeightKey.self, value: g.size.height)
                }
            )
            // Pad chrome above the software keyboard (finder ignoresSafeArea, so
            // SwiftUI's default avoidance does not lift Scene / AO / shutter).
            Color.clear.frame(height: keyboardLift(safeBottom: safeBottom, keyboardHeight: keyboardHeight, keyboardLatched: keyboardLatched))
        }
        .zIndex(12)
        .animation(.easeOut(duration: 0.22), value: keyboardHeight)
        .onPreferenceChange(BottomChromeHeightKey.self) { h in
            if abs(h - measuredBottomChromeH) >= 1 { measuredBottomChromeH = h }
        }

        }
    }

    private func finderTransientLayer(size: CGSize, bottomScrim: CGFloat, safeBottom: CGFloat, keyboardHeight: CGFloat) -> some View {
        ZStack {
        if let captureError {
            VStack {
                Spacer(minLength: 0)
                Text(captureError)
                    .font(AppTheme.caption())
                    .foregroundStyle(AppTheme.danger)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(AppTheme.agentStatusBg))
                    .padding(.bottom, bottomScrim + 8 + keyboardLift(safeBottom: safeBottom, keyboardHeight: keyboardHeight, keyboardLatched: sceneKeyboardLatched))
            }
            .allowsHitTesting(false)
            .zIndex(16)
        }

        // Mid-finder AO apply burst — impossible to miss dial writes.
        // Drawn after the chrome layer so the look rail cannot cover it.
        if showApplyBurst, !CameraFinderReadout.meaningfulDiffs(optimizer.coreDiffs).isEmpty {
            ApplyBurstBanner(diffs: CameraFinderReadout.meaningfulDiffs(optimizer.coreDiffs))
                .padding(.horizontal, 20)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .allowsHitTesting(false)
                .zIndex(15)
        }

        // Capture feedback ABOVE chrome + preview (B20 sat at zIndex 8–9 under chrome 10;
        // ~80ms flash was also easy to miss; heavy haptic was gated on Photos save).
        if let freeze = captureFreezeImage {
            Image(uiImage: freeze)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .clipped()
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .zIndex(90)
        }
        if showCaptureFlash {
            Color.white
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .zIndex(91)
        }
        if showSavedChip {
            VStack {
                Spacer(minLength: 0)
                Text("Saved")
                    .font(AppTheme.caption())
                    .foregroundStyle(AppTheme.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(AppTheme.agentStatusBg)
                            .overlay(Capsule().stroke(AppTheme.border.opacity(0.5), lineWidth: 1))
                    )
                    .padding(.bottom, bottomScrim + 4 + (keyboardLift(safeBottom: safeBottom, keyboardHeight: keyboardHeight, keyboardLatched: sceneKeyboardLatched)))
            }
            .allowsHitTesting(false)
            .zIndex(92)
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
        }
        // Section D: opt-in bracket capture progress — small,
        // non-modal, above the saved chip while it runs.
        if bracketCapture.isSavingBracketData {
            VStack {
                Spacer(minLength: 0)
                Text("Saving improvement data…")
                    .font(AppTheme.caption())
                    .foregroundStyle(AppTheme.ink)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(AppTheme.agentStatusBg)
                            .overlay(Capsule().stroke(AppTheme.border.opacity(0.5), lineWidth: 1))
                    )
                    .padding(.bottom, bottomScrim + 48 + (keyboardLift(safeBottom: safeBottom, keyboardHeight: keyboardHeight, keyboardLatched: sceneKeyboardLatched)))
            }
            .allowsHitTesting(false)
            .zIndex(92)
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
        }

        if showCoachMarks {
            CameraCoachMarksView(step: $coachStep) {
                showCoachMarks = false
                CameraCoachMarksStore.markSeen()
            }
            .transition(.opacity)
            .zIndex(20)
        }

        if showFirstPhotoGuidance {
            VStack {
                Spacer()
                FirstPhotoGuidanceCard(
                    onTry: { startGuidedPreoptimize() },
                    onSkip: {
                        FirstPhotoExperiment.live().markSkipped()
                        showFirstPhotoGuidance = false
                    }
                )
                .padding(.horizontal, 16)
                .padding(.bottom, bottomScrim + 12 + (keyboardLift(safeBottom: safeBottom, keyboardHeight: keyboardHeight, keyboardLatched: sceneKeyboardLatched)))
            }
            .zIndex(90)
            .transition(.opacity)
        }

        if let card = postSaveCard {
            ZStack {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .onTapGesture { dismissPostSaveCard(action: "backdrop") }
                PostSaveCard(
                    model: card,
                    onNext: { dismissPostSaveCard(action: "try_another") },
                    onRemind: {
                        dismissPostSaveCard(action: "remind")
                        Task { await PushNotificationManager.shared.requestReminderPermission(source: "post_save_card") }
                    }
                )
            }
            .transition(.opacity)
            .zIndex(95)
        }
                    }
    }

    /// Window safe-area insets for full-bleed viewfinders (GeometryProxy insets are zero after ignoresSafeArea).
    private static func keyWindowSafeAreaInsets() -> UIEdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap { $0.windows }
        if let key = windows.first(where: { $0.isKeyWindow }) {
            return key.safeAreaInsets
        }
        return windows.first?.safeAreaInsets ?? .zero
    }

    private func isCompactChrome(width: CGFloat, height: CGFloat) -> Bool {
        if horizontalSizeClass == .regular { return false }
        return width <= 375 || height < 700
    }

    /// Build 28: one primary status surface at a time — don't stack top recipe badge +
    /// AgentStatusPill ("Matching…") + bottom BeforeAfter marketing chip + pan cues.
    private var isStatusBusy: Bool {
        isRecommending || optimizer.phase.isRunning
    }

    /// Prefer short status / look toast over persistent recipe badge while busy.
    /// Before/after chip only when Ready and not mid-Recommend / mid-burst.
    /// (Currently not rendered on the finder — kept for the detail sheet.)
    private var showsBeforeAfterChip: Bool {
        guard case .ready = optimizer.phase else { return false }
        guard !showApplyBurst, !isRecommending else { return false }
        return !optimizer.coreDiffs.isEmpty
    }

    /// Undo availability for the overflow sheet — same condition as the old
    /// result row: a completed optimize with something to revert.
    private var undoOptimizeAvailable: Bool {
        guard case .ready = optimizer.phase else { return false }
        return !optimizer.coreDiffs.isEmpty || session.appliedRecipeTitle != nil
    }

    /// Hide pan-edge chrome while Recommend/AO status is the primary surface.
    private var showsPanCues: Bool {
        !isStatusBusy && !showApplyBurst
    }

    /// Short status for AgentStatusPill — never marketing recipe titles.
    /// Nil when Ready + BeforeAfterChip already carries the outcome (avoid double stack).
    private var primaryStatusCopy: String? {
        if let s = recommendChromeStatus, !s.isEmpty { return s }
        if optimizer.phase.isRunning {
            let copy = optimizer.phase.statusCopy
            return copy.isEmpty ? "Optimizing…" : copy
        }
        if let w = optimizer.verifyWarning, !w.isEmpty { return w }
        if case .ready = optimizer.phase, optimizer.isCloudRefining { return "Ready · refining…" }
        if case .ready = optimizer.phase, optimizer.suggestedLook != nil {
            let name = optimizer.suggestedLook?.displayName ?? "look"
            return "Ready · \(name)"
        }
        if case .error(let msg) = optimizer.phase { return msg }
        // Ready with diffs → BeforeAfterChip is the status; idle → nothing.
        if case .ready = optimizer.phase { return nil }
        let pill = optimizer.pillStatus
        return pill.isEmpty ? nil : pill
    }

    /// Pinch on the live finder. Starts from the current zoom (recipe, chips,
    /// or a previous pinch) and stays inside this camera's min/max. Does not
    /// switch UW / Wide / Tele — those stay on the Lens controls.
    private var finderPinchZoom: some Gesture {
        MagnificationGesture()
            .onChanged { magnification in
                if pinchBaseZoom == nil {
                    pinchBaseZoom = session.zoomFactor
                    isPinchingZoom = true
                }
                session.applyPinchZoom(
                    start: pinchBaseZoom ?? session.zoomFactor,
                    magnification: Double(magnification)
                )
            }
            .onEnded { _ in
                let start = pinchBaseZoom ?? session.zoomFactor
                pinchBaseZoom = nil
                isPinchingZoom = false
                suppressFocusTapUntil = Date().addingTimeInterval(CameraZoomPolicy.focusTapSuppression)
                if CameraZoomPolicy.didChangeZoom(from: start, to: session.zoomFactor) {
                    optimizer.markDirty(session: session)
                }
            }
    }

    private func handleFinderTap(
        at location: CGPoint,
        size: CGSize,
        topChromeH: CGFloat,
        bottomScrim: CGFloat,
        safeBottom: CGFloat
    ) {
        if CameraZoomPolicy.shouldSuppressFocusTap(now: Date(), until: suppressFocusTapUntil) {
            return
        }
        // Dismiss Scene keyboard on finder tap (also sets AE/AF).
        if sceneFieldFocused { dismissSceneKeyboard() }
        // Keep focus taps out of the measured top/bottom chrome so Photo/Video,
        // flash / flip / ···, and the scene field stay tappable.
        let y = location.y
        let kbPad = keyboardLift(safeBottom: safeBottom, keyboardHeight: keyboardHeight, keyboardLatched: sceneKeyboardLatched)
        guard FinderChromeLayout.allowsFocusTap(
            y: y,
            viewHeight: size.height,
            topChrome: topChromeH,
            bottomChrome: bottomScrim,
            keyboardPad: kbPad
        ) else { return }
        let pt = CGPoint(
            x: location.x / size.width,
            y: location.y / size.height
        )
        // UI-space tap → device point of interest; the reticle
        // keeps the UI point.
        session.focusOnUIPoint(pt, lock: entitlements.canApplyDials)
    }

    private func zoomReadout(bottomInset: CGFloat) -> some View {
        VStack {
            Spacer(minLength: 0)
            Text(CameraZoomPolicy.label(session.zoomFactor))
                .font(AppTheme.monoSm())
                .foregroundStyle(AppTheme.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(AppTheme.agentStatusBg))
                .padding(.bottom, bottomInset + 8)
                .accessibilityLabel("Zoom \(CameraZoomPolicy.label(session.zoomFactor))")
                .accessibilityIdentifier("camera.zoomReadout")
        }
    }

    private var activePanCue: ViewfinderPanCue? {
        ViewfinderPanCueResolver.resolve(
            recipeId: session.appliedRecipeId ?? optimizer.chosenRecipeId,
            agentPhase: optimizer.phase,
            agentStatus: {
                if let s = optimizer.senseSummary, !s.isEmpty { return s }
                let copy = optimizer.phase.statusCopy
                return copy.isEmpty ? nil : copy
            }(),
            agentPanCue: optimizer.panCue
        )
    }

    private func topOverlay(compact: Bool, width: CGFloat, topSafeInset: CGFloat, mediaMode: MediaMode) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                floatingIcon(
                    VideoCapturePolicy.usesTorchInsteadOfFlash(mediaMode)
                        ? (session.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        : session.flash.icon,
                    accessibility: VideoCapturePolicy.usesTorchInsteadOfFlash(mediaMode)
                        ? (session.torchOn ? "Torch On" : "Torch Off")
                        : "Flash \(session.flash.modeCaption)"
                ) {
                    cycleFlash()
                }
                Spacer(minLength: 4)
                if session.focusLocked || session.exposureLocked {
                    // The lock badge doubles as the quick "Reset camera" — it only
                    // exists in the modified state, so it adds no chrome (#133).
                    Button {
                        resetCamera(source: "aeaf_badge")
                    } label: {
                        HStack(spacing: 4) {
                            Text("AE/AF LOCK")
                                .font(AppTheme.overline())
                            Image(systemName: "arrow.counterclockwise")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(AppTheme.aeLock)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(AppTheme.agentStatusBg))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Exposure and focus locked")
                    .accessibilityHint("Resets the camera to defaults")
                    .accessibilityIdentifier("camera.aeafLock.reset")
                }
                if horizon.isAvailable {
                    Circle()
                        .fill(horizon.isLevel ? AppTheme.agentReady : AppTheme.agentWarn)
                        .frame(width: 8, height: 8)
                        .rotationEffect(.degrees(-horizon.rollDegrees))
                        .allowsHitTesting(false)
                }
                // Mode pill removed from top bar — mode is announced once as the
                // small label above the shutter. Top chrome is flash, AE/AF LOCK,
                // flip, overflow only.
                floatingIcon("arrow.triangle.2.circlepath.camera", accessibility: "Flip camera") {
                    guard VideoCapturePolicy.canFlipCamera(
                        isRecording: session.isRecording,
                        isFinishing: session.isFinishingRecording
                    ) else { return }
                    flipCameraWithFeedback()
                }
                // Upgrade entry — hidden once Pro.
                if !entitlements.isPro {
                    Button {
                        Analytics.shared.track("upgrade_tap", props: ["source": "top_chrome"])
                        entitlements.presentHardPaywall(trigger: "upgrade_top", force: true)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "crown.fill")
                                .font(.caption2.weight(.bold))
                            Text("Pro")
                                .font(AppTheme.caption().weight(.bold))
                        }
                        .foregroundStyle(AppTheme.accentOnAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(AppTheme.accent))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Upgrade to Pro")
                    .accessibilityHint("Opens the Pro upgrade")
                }
                floatingIcon("ellipsis", accessibility: "More") {
                    showOverflow = true
                }
            }

            if let chromeToast {
                Text(chromeToast)
                    .font(AppTheme.caption())
                    .foregroundStyle(AppTheme.ink)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(AppTheme.agentStatusBg))
                    .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .move(edge: .top)))
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("camera.chromeToast")
            }

            // Statuses live on top — the center of the finder stays clear.
            // Single status line, then the chip row.
            statusSection(compact: compact, width: width)
        }
        .padding(.horizontal, compact ? 10 : 14)
        // Sit snug under status bar / Dynamic Island (inset + ~6pt clearance).
        .padding(.top, topSafeInset + 6)
        .contentShape(Rectangle())
        .background(
            LinearGradient(
                colors: [AppTheme.cameraScrim.opacity(0.85), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 88 + topSafeInset)
            .frame(maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
        )
    }

    /// Statuses on top: single status line + chip row. The center of the
    /// finder stays clear for the actual photography.
    private func statusSection(compact: Bool, width: CGFloat) -> some View {
        let hPad: CGFloat = compact ? 10 : 14
        let showsHSL: Bool = {
            guard case .ready = optimizer.phase else { return false }
            return CameraFinderReadout.compactHSLLabel(session.colorGrade) != nil
        }()
        let showsLook = lookChipMode != nil
        let stackChips = FinderChromeLayout.stacksHSLAndLook(
            width: width,
            hasHSL: showsHSL,
            hasLook: showsLook
        )
        return VStack(spacing: compact ? 6 : 8) {
            // Single primary status: the transient selfie pill *replaces* the status
            // for ~2 s (never stacks), then busy Recommend/AO, or ready warnings.
            if resetStatusVisible {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption.weight(.bold))
                    Text(CameraDefaults.resetStatusCopy)
                        .font(AppTheme.bodySmMedium())
                        .lineLimit(1)
                }
                .foregroundStyle(AppTheme.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(AppTheme.agentStatusBg))
                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .scale(scale: 0.94)))
                .allowsHitTesting(false)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("camera.resetStatus")
            } else if appliedFeedbackPillVisible, !isStatusBusy,
               let title = appliedFeedback?.pillTitle {
                AppliedFeedbackPill(title: title, detail: appliedFeedback?.pillDetail)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            } else if isStatusBusy || primaryStatusCopy != nil {
                AgentStatusPill(
                    phase: optimizer.phase,
                    verifyWarning: nil,
                    statusOverride: primaryStatusCopy ?? recommendChromeStatus ?? optimizer.pillStatus,
                    isBusy: isRecommending || optimizer.phase.isRunning,
                    onStop: isStatusBusy ? { optimizer.clear(); cancelInFlightVoiceIntent() } : nil,
                    onTapDetail: { showTeach = true }
                )
            }

            // HSL and the look chip share a row only when they fit. On phones
            // they stack so Apply / Dismiss stay on one line.
            Group {
                if stackChips {
                    VStack(spacing: compact ? 6 : 8) {
                        if showsHSL { hslReadoutChip }
                        if showsLook { lookChipView.frame(maxWidth: .infinity) }
                    }
                } else {
                    HStack(spacing: 8) {
                        if showsHSL { hslReadoutChip }
                        if showsLook { lookChipView }
                    }
                }
            }
            .padding(.horizontal, hPad)
        }
    }

    @ViewBuilder
    private var hslReadoutChip: some View {
        if let label = CameraFinderReadout.compactHSLLabel(session.colorGrade) {
            Button {
                openControlsDrawer(tab: .core)
            } label: {
                Text(label)
                    .font(AppTheme.monoSm())
                    .foregroundStyle(AppTheme.ink)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        Capsule()
                            .fill(AppTheme.agentStatusBg)
                            .overlay(Capsule().stroke(AppTheme.border.opacity(0.7), lineWidth: 1))
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hue saturation luminosity \(label)")
            .accessibilityHint("Opens color dials")
            .accessibilityIdentifier("camera.hslReadout")
        }
    }

    @ViewBuilder
    private var lookChipView: some View {
        if let mode = lookChipMode {
            LookChip(
                mode: mode,
                onApply: {
                    if let look = optimizer.suggestedLook {
                        Analytics.shared.track("look_applied", props: ["look_id": look.id, "source": "chip"])
                    }
                    optimizer.applySuggestedLook(session: session)
                },
                onDismiss: {
                    if let look = optimizer.suggestedLook {
                        Analytics.shared.track("look_dismissed", props: ["look_id": look.id, "source": "chip"])
                    }
                    optimizer.dismissSuggestedLook()
                },
                onClear: {
                    if let look = session.activeCreativeLook {
                        let auto = look.id == optimizer.autoAppliedLookId
                        Analytics.shared.track("look_undone", props: AutoOptimizeController.lookUndoneProps(
                            lookId: look.id,
                            autoApplied: auto,
                            source: "chip",
                            runId: optimizer.joinableRunId,
                            recipeId: optimizer.chosenRecipeId
                        ))
                        if auto { optimizer.autoAppliedLookId = nil }
                    }
                    session.clearActiveLook()
                },
                onOpenLooks: {
                    openControlsDrawer(tab: .looks)
                }
            )
        }
    }

    private func bottomOverlay(compact: Bool, width: CGFloat, bottomSafeInset: CGFloat, mediaMode: MediaMode) -> some View {
        let hPad: CGFloat = width <= 320 ? 8 : (compact ? 12 : 16)

        return VStack(spacing: compact ? 6 : 8) {
            // Bottom holds the controls: scene field + mic, then the shutter
            // with Photo/Video and the last photo on its left. Statuses live on top.

            // Scene text field — always visible, with the mic button inline.
            sceneFieldRow(compact: compact)
                .padding(.horizontal, hPad)

            // Transient suggestion chips live here, above the shutter.
            if let alsoId = optimizer.alsoTryRecipeId, !optimizer.phase.isRunning {
                Button {
                    let parent = optimizer.joinableRunId
                    Analytics.shared.track("also_try_tap", props: AutoOptimizeController.alsoTryTapProps(
                        recipeId: alsoId,
                        fromRecipeId: optimizer.chosenRecipeId ?? "",
                        runId: parent
                    ))
                    session.appliedRecipeId = nil
                    // One-shot: this run applies the runner-up. Do not write
                    // router.stagedRecipeId — that pin survives later AO taps.
                    Task { await runOptimize(trigger: "also_try", parentRunId: parent, alsoTryRecipeId: alsoId) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "shuffle")
                        Text("Also try: \(optimizer.alsoTryRecipeTitle ?? alsoId)")
                            .font(AppTheme.caption())
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(AppTheme.agentStatusBg))
                }
                .foregroundStyle(AppTheme.ink)
                .padding(.horizontal, hPad)
            }

            if captureReadiness.isOptimizedCaptureReady,
               FeatureFlags().captureReadyUIEnabled {
                CaptureReadyBanner()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            shutterRow(compact: compact, hPad: hPad, mediaMode: mediaMode)

        }
        // Keep shutter / CTAs clear of the home indicator (prior 10pt gap + inset).
        .padding(.bottom, 10 + bottomSafeInset)
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        // Absorb near-misses on chrome so they never reach the finder tap.
        .contentShape(Rectangle())
        .background(
            LinearGradient(
                colors: [.clear, AppTheme.cameraScrimStrong],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        )
    }

    private var isVoiceListening: Bool {
        if case .recording = voice.phase { return true }
        if case .uploading = voice.phase { return true }
        return false
    }

    /// Scene text field — always visible, with the mic button inline.
    /// Tapping the mic dictates; partials stream into the field.
    private func sceneFieldRow(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                // Real TextField so STT partials stream into a visible text box (App Review).
                TextField("Describe the scene…", text: $workspace.sceneNote, axis: .vertical)
                    .lineLimit(1...3)
                    .font(AppTheme.bodySm())
                    .foregroundStyle(AppTheme.ink)
                    .focused($sceneFieldFocused)
                    .submitLabel(.return)
                    .onSubmit { submitSceneQuery() }
                    .simultaneousGesture(TapGesture().onEnded {
                        sceneFieldEditing = true
                    })
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.radiusSm, style: .continuous)
                            .fill(AppTheme.agentStatusBg)
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.radiusSm, style: .continuous)
                                    .stroke(
                                        isVoiceListening ? AppTheme.accent.opacity(0.7) : AppTheme.border.opacity(0.7),
                                        lineWidth: 1
                                    )
                            )
                    )
                    .onChange(of: workspace.sceneNote) { _, new in
                        workspace.sceneFromViewfinder = false
                        // Vertical-axis fields insert a newline on Return instead of submitting.
                        if new.contains("\n") {
                            workspace.sceneNote = new.replacingOccurrences(of: "\n", with: " ")
                                .trimmingCharacters(in: .whitespaces)
                            submitSceneQuery()
                        }
                    }

                if isDescribingScene {
                    ProgressView().scaleEffect(0.7)
                } else {
                    Button {
                        voice.toggle(
                            onPartial: { applyCameraVoicePartial($0) },
                            onTranscript: { applyCameraVoiceFinal($0) }
                        )
                    } label: {
                        Image(systemName: isVoiceListening ? "mic.fill" : "mic")
                            .font(.body.weight(.medium))
                            .foregroundStyle(isVoiceListening ? AppTheme.accent : AppTheme.inkSecondary)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(AppTheme.agentStatusBg))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isVoiceListening ? "Stop dictation" : "Dictate scene")
                }
            }

            if case .error(let msg) = voice.phase {
                Button {
                    voice.clearError()
                } label: {
                    Text(msg)
                        .font(AppTheme.caption())
                        .foregroundStyle(AppTheme.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(msg)
                .accessibilityHint("Dismisses the voice error")
            }
        }
    }

    private func shutterRow(compact: Bool, hPad: CGFloat, mediaMode: MediaMode) -> some View {
        let outer: CGFloat = compact ? FinderChromeLayout.shutterOuterCompact : FinderChromeLayout.shutterOuterRegular
        let inner: CGFloat = compact ? 56 : 62
        // Thumbnail and Photo/Video stack on the left of the shutter. Optimize stays on the right.
        let leadingWidth = FinderChromeLayout.shutterLeadingClusterWidth(compact: compact)

        return VStack(spacing: 4) {
            // Mode announced once, small label above the shutter.
            if session.isRecording, let started = session.recordingStartedAt {
                TimelineView(.periodic(from: started, by: 0.25)) { context in
                    Text(VideoCapturePolicy.formatDuration(context.date.timeIntervalSince(started)))
                        .font(AppTheme.overline())
                        .foregroundStyle(AppTheme.danger)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Recording \(VideoCapturePolicy.formatDuration(context.date.timeIntervalSince(started)))")
                }
            } else if let modeTitle = finderModeTitle {
                Text(modeTitle)
                    .font(AppTheme.overline())
                    .foregroundStyle(AppTheme.inkSecondary)
                    .allowsHitTesting(false)
            }

            HStack(spacing: 0) {
                // Last photo above Photo/Video, both left of the shutter and
                // clear of the drawer handle, which ends above this chrome.
                VStack(spacing: 6) {
                    lastPhotoButton(compact: compact)
                    mediaModePicker(mediaMode: mediaMode)
                }
                .frame(width: leadingWidth, alignment: .leading)

                Spacer(minLength: 4)

                Button {
                    Analytics.shared.track("shutter_tap", props: [
                        "source": "camera",
                        "media": mediaMode.rawValue,
                    ])
                    Task { await handleShutter() }
                } label: {
                    ZStack {
                        Circle()
                            .stroke(AppTheme.shutterRing, lineWidth: compact ? 3 : 4)
                            .frame(width: outer, height: outer)
                        if mediaMode == .video {
                            if session.isRecording {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(AppTheme.danger)
                                    .frame(width: inner * 0.42, height: inner * 0.42)
                            } else {
                                Circle()
                                    .fill(AppTheme.danger.opacity(isCapturing ? 0.55 : 1))
                                    .frame(width: inner, height: inner)
                            }
                        } else {
                            Circle()
                                .fill(AppTheme.shutterCore.opacity(isCapturing ? 0.55 : 1))
                                .frame(width: inner, height: inner)
                        }
                    }
                    .scaleEffect(shutterPressScale)
                }
                .buttonStyle(.plain)
                .disabled(isCapturing || session.isFinishingRecording)
                .accessibilityLabel(mediaMode == .video
                    ? (session.isRecording ? "Stop recording" : "Start recording")
                    : "Shutter")
                // Hold to compare: long-press shows the original. Replaces the
                // old Hold to compare pill.
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                        guard session.activeCreativeLook != nil
                                || session.previewLUTId != nil
                                || !session.colorGrade.isIdentity else { return }
                        comparingOriginal = true
                        // Phase 3 outcome label: user inspected before vs after.
                        Analytics.shared.track("optimize_beforeafter_toggle", props: [
                            "expanded": "1",
                            "recipe_id": optimizer.chosenRecipeId ?? "",
                            "run_id": optimizer.lastRunId ?? "",
                        ])
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0).onEnded { _ in
                        if comparingOriginal { comparingOriginal = false }
                    }
                )

                Spacer(minLength: 4)

                // Auto Optimize — the primary CTA, right of the shutter.
                aoPrimaryButton(compact: compact)
            }

            // Funnel proposal, first-session journey step 1: the Auto Optimize
            // action in the thumb zone carries one line of benefit copy.
            // While the once-per-process Vision warmup is still running, the
            // same caption slot (same font, same one line — no layout shift)
            // carries the warmup percent instead, so a first tap that lands
            // early reads as "still warming up", not as a hang. At 100% the
            // benefit copy returns.
            Text(aoCaptionCopy(mediaMode: mediaMode))
                .font(AppTheme.caption())
                .foregroundStyle(AppTheme.inkSecondary)
                .allowsHitTesting(false)
                .accessibilityIdentifier("camera.aoCaption")
        }
        .padding(.horizontal, hPad)
    }

    /// The one-line caption under the Auto Optimize CTA. Warmup progress
    /// (truthful stage completions from `VisionWarmupProgress`) takes the
    /// slot only while the warmup is actually running. `mediaMode` comes
    /// from `shutterRow`, which is the only place this caption is shown.
    private func aoCaptionCopy(mediaMode: MediaMode) -> String {
        if warmupProgress.state.isWarming {
            return "Warming up… \(warmupProgress.state.percentComplete)%"
        }
        return workspace.finderMediaMode == .video
            ? "Recipe settings apply while you record"
            : "One tap for better light and color"
    }

    /// Finder CTA label. Proposal failure behaviour: after a failed run the
    /// progress state is replaced with "Try Auto Optimize" (the original is
    /// preserved and no paywall follows a failed attempt).
    private var aoButtonTitle: String {
        if optimizer.phase.isRunning { return "Working…" }
        if case .error = optimizer.phase { return "Try Auto Optimize" }
        return "Optimize"
    }

    /// Auto Optimize as the primary finder CTA: filled accent, sparkles icon.
    /// Keeps the running state (ProgressView + "Working…") and disabled-while-running.
    private func aoPrimaryButton(compact: Bool) -> some View {
        Button {
            Analytics.shared.track("ao_tap", props: ["source": "finder"])
            Task { await runOptimize(trigger: "manual") }
        } label: {
            HStack(spacing: 6) {
                if optimizer.phase.isRunning {
                    ProgressView()
                        .scaleEffect(0.8)
                        .tint(AppTheme.accentOnAccent)
                } else {
                    Image(systemName: "sparkles")
                        .font(.callout.weight(.bold))
                }
                Text(aoButtonTitle)
                    .font(AppTheme.bodySmMedium())
            }
            .foregroundStyle(AppTheme.accentOnAccent)
            .padding(.horizontal, compact ? 14 : 16)
            .padding(.vertical, compact ? 10 : 12)
            .background(
                Capsule()
                    .fill(AppTheme.accent)
                    .shadow(color: AppTheme.accent.opacity(0.35), radius: 8, x: 0, y: 2)
            )
            .opacity(optimizer.phase.isRunning ? 0.85 : 1)
        }
        .buttonStyle(.plain)
        .disabled(optimizer.phase.isRunning)
        .accessibilityLabel("Auto Optimize")
        .accessibilityHint("Runs Auto Optimize on the current scene")
    }

    /// Last captured photo thumbnail — opens that photo full screen. Subtle
    /// placeholder until the first capture this session, when it opens Photos
    /// (add-only library access, so we can't read earlier shots ourselves).
    private func lastPhotoButton(compact: Bool) -> some View {
        Button {
            Analytics.shared.track("last_photo_tap", props: ["source": "finder"])
            if workspace.lastCaptureImage != nil {
                showLastPhoto = true
            } else if let url = URL(string: "photos-redirect://") {
                UIApplication.shared.open(url)
            }
        } label: {
            Group {
                if let img = workspace.lastCaptureImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(AppTheme.inkTertiary)
                }
            }
            .frame(width: compact ? 50 : 56, height: compact ? 50 : 56)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.35), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Last photo")
        .accessibilityHint("Opens your most recent photo")
    }

    // MARK: - Chrome revamp: side rails + controls drawer

    /// Opens the slide-out controls drawer on the given tab.
    private func openControlsDrawer(tab: ControlsSheet.Tab) {
        workspace.drawerTab = tab
        if tab == .looks, let active = session.activeCreativeLook {
            drawerLookIntensity = active.resolvedIntensity
        } else if tab == .looks, let suggested = optimizer.suggestedLook {
            drawerLookIntensity = suggested.resolvedIntensity
        }
        if DuoLayoutPolicy.usesInnerSplit(horizontalSizeClass: horizontalSizeClass) {
            workspace.inspectorTab = tab == .looks ? .looks : .controls
            Analytics.shared.track("controls_drawer_open", props: ["tab": tab.rawValue, "layout": "duo_inner"])
            return
        }
        Analytics.shared.track("controls_drawer_open", props: ["tab": tab.rawValue])
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            workspace.showControlsDrawer = true
        }
    }


    /// Side chrome: controls drawer (left, slides as one unit with its handle)
    /// and the filter rail (right edge). Vertically centered between the top
    /// and bottom chrome so the feed's center stays clear.
    /// Top inset starts below the measured top chrome so the drawer never covers
    /// the look chip; the rail steps aside while the drawer is open so the handle
    /// never sits under it (see `SideChromeLayout`).
    private func sideChrome(compact: Bool, screenWidth: CGFloat, topInset: CGFloat, bottomInset: CGFloat, keyboardLatched: Bool) -> some View {
        let drawerW = SideChromeLayout.drawerWidth(compact: compact, screenWidth: screenWidth)
        let showsRail = SideChromeLayout.showsRail(
            drawerOpen: workspace.showControlsDrawer,
            keyboardActive: keyboardLatched || sceneKeyboardActive
        )
        return ZStack(alignment: .leading) {
            // Drawer panel + attached handle — one sliding unit. Closed, only
            // the handle peeks out at the left edge.
            HStack(spacing: 0) {
                controlsDrawerPanel(compact: compact)
                    .frame(width: drawerW)
                    .frame(maxHeight: .infinity)
                drawerHandleButton(compact: compact)
                    .padding(.leading, SideChromeLayout.handleGap)
            }
            .frame(maxHeight: .infinity)
            .offset(x: workspace.showControlsDrawer ? 0 : -drawerW)
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: workspace.showControlsDrawer)

            // Filter rail pinned to the right edge. Removed from the hierarchy
            // while the drawer or scene keyboard is up, so it cannot cover Optimize.
            if showsRail {
                filterRail(compact: compact)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .padding(.trailing, SideChromeLayout.railTrailingPad)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: topInset)
        .animation(.easeOut(duration: 0.22), value: showsRail)
        .padding(.top, topInset)
        .padding(.bottom, FinderChromeLayout.sideChromeBottomClearance(bottomChrome: bottomInset))
    }

    /// Big, easy-to-tap handle for the controls drawer. Toggles open/closed.
    private func drawerHandleButton(compact: Bool) -> some View {
        Button {
            if workspace.showControlsDrawer {
                Analytics.shared.track("controls_drawer_close", props: ["source": "handle"])
                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                    workspace.showControlsDrawer = false
                }
            } else {
                openControlsDrawer(tab: workspace.drawerTab)
            }
        } label: {
            Image(systemName: workspace.showControlsDrawer ? "chevron.left" : "slider.horizontal.3")
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                .frame(width: 56, height: 56)
                .background(Circle().fill(Color.black.opacity(0.45)))
                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(workspace.showControlsDrawer ? "Close controls" : "Open controls")
        .accessibilityHint("Slides the manual controls drawer in or out")
    }

    /// The slide-out drawer panel. Mostly transparent (ultra-thin material) and
    /// narrow so the camera feed stays visible behind and around it.
    private func controlsDrawerPanel(compact: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    Analytics.shared.track("controls_drawer_close", props: ["source": "chevron"])
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        workspace.showControlsDrawer = false
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.inkSecondary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close controls")

                Text("Controls")
                    .font(AppTheme.bodySmMedium())
                    .foregroundStyle(AppTheme.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ControlsSheet.Tab.allCases) { t in
                        Button {
                            workspace.drawerTab = t
                        } label: {
                            Text(t.rawValue)
                                .font(AppTheme.caption().weight(.semibold))
                                .foregroundStyle(workspace.drawerTab == t ? AppTheme.accentOnAccent : AppTheme.inkSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(workspace.drawerTab == t ? AppTheme.accent : Color.white.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(t.rawValue) controls")
                    }
                }
                .padding(.horizontal, 12)
            }
            .padding(.bottom, 8)

            ScrollView {
                ControlsPanelView(
                    session: session,
                    optimizer: optimizer,
                    tab: workspace.drawerTab,
                    lookIntensity: $drawerLookIntensity,
                    onLookApplied: { look in
                        Analytics.shared.track("look_applied", props: ["look_id": look.id, "source": "drawer"])
                    }
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 16)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
        )
        .padding(.vertical, 4)
    }

    /// Right-edge vertical rail of filter/look icon buttons. Tapping applies
    /// the look through the same path as the Looks tab.
    private var filterRailLooks: [(id: String, icon: String)] {
        [
            ("warmGlow", "sun.max"),
            ("goldenHour", "sunset"),
            ("monoInk", "circle.lefthalf.filled"),
            ("crispCool", "snowflake"),
            ("moodyFilm", "film"),
        ]
    }

    private func filterRail(compact: Bool) -> some View {
        VStack(spacing: compact ? 10 : 12) {
            filterRailButton(
                icon: "slash.circle",
                label: "No look",
                isActive: session.activeCreativeLook == nil,
                action: clearRailLook
            )
            ForEach(filterRailLooks, id: \.id) { item in
                filterRailButton(
                    icon: item.icon,
                    label: CreativeLookCatalog.displayName(for: item.id),
                    isActive: session.activeCreativeLook?.id == item.id,
                    action: { applyRailLook(id: item.id) }
                )
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .background(Capsule().fill(Color.black.opacity(0.35)))
    }

    private func filterRailButton(icon: String, label: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(isActive ? .bold : .medium))
                .foregroundStyle(isActive ? AppTheme.accentOnAccent : AppTheme.ink)
                .frame(width: 40, height: 40)
                .background(
                    Circle()
                        .fill(isActive ? AppTheme.accent : Color.white.opacity(0.12))
                        .overlay(Circle().stroke(isActive ? AppTheme.accent : Color.white.opacity(0.25), lineWidth: 1))
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityHint(isActive ? "Active look" : "Applies this look")
    }

    private func applyRailLook(id: String) {
        guard entitlements.canApplyDials else {
            entitlements.presentHardPaywall(trigger: "dials_locked")
            return
        }
        let look = CreativeLook(id: id, intensity: CreativeLookCatalog.defaultIntensity)
        session.setActiveLook(look, owner: .user)
        optimizer.dismissSuggestedLook()
        Analytics.shared.track("look_applied", props: ["look_id": id, "source": "filter_rail"])
        optimizer.markDirty(session: session)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func clearRailLook() {
        let look = session.activeCreativeLook
        let auto = look?.id == optimizer.autoAppliedLookId
        if auto {
            optimizer.autoAppliedLookId = nil
        }
        session.clearActiveLook()
        Analytics.shared.track("look_undone", props: AutoOptimizeController.lookUndoneProps(
            lookId: look?.id,
            autoApplied: auto,
            source: "filter_rail",
            runId: optimizer.joinableRunId,
            recipeId: optimizer.chosenRecipeId
        ))
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Mode title for the small label above the shutter — announced once.
    private var finderModeTitle: String? {
        Recipe.chromeTitle(
            forStoredTitle: session.appliedRecipeTitle,
            id: session.appliedRecipeId
        )
    }

    private var lookChipMode: LookChip.Mode? {
        if let active = session.activeCreativeLook {
            return .active(active)
        }
        if let suggested = optimizer.suggestedLook {
            return .suggested(suggested)
        }
        return nil
    }

    /// Shared Free Peek Optimize pool remaining (Pro / unlimited → true). Used for auto re-run gate + paywall on tap — not for button disabled/gray.
    private var canOptimize: Bool { optimizer.canRun(entitlements: entitlements) }

    private var ruleOfThirds: some View {
        GeometryReader { g in
            Path { p in
                let w = g.size.width, h = g.size.height
                p.move(to: .init(x: w/3, y: 0)); p.addLine(to: .init(x: w/3, y: h))
                p.move(to: .init(x: 2*w/3, y: 0)); p.addLine(to: .init(x: 2*w/3, y: h))
                p.move(to: .init(x: 0, y: h/3)); p.addLine(to: .init(x: w, y: h/3))
                p.move(to: .init(x: 0, y: 2*h/3)); p.addLine(to: .init(x: w, y: 2*h/3))
            }
            .stroke(Color.white.opacity(0.22), lineWidth: 1)
        }
    }

    // MARK: - Actions

    /// Live STT: paint base + current utterance (partial or final) without flash-empty.
    private func applyCameraVoicePartial(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if voiceDictationBase.isEmpty {
            workspace.sceneNote = t
        } else if t.isEmpty {
            workspace.sceneNote = voiceDictationBase
        } else {
            workspace.sceneNote = voiceDictationBase + " " + t
        }
        workspace.sceneFromViewfinder = false
    }

    /// Endpointed utterance (silence pause or tap-Stop): APPLY-FILTERS → Recommend SSE
    /// with **this utterance** as message (server #119 forces B&W → monoInk); else AO.
    /// Latest utterance cancels any in-flight Recommend/AO — looks don't stack.
    private func applyCameraVoiceFinal(_ text: String) {
        // Partials already paint the full Speech transcript into workspace.sceneNote for display.
        // Intent matching + Recommend message use **last utterance only**, not the note.
        let plan = ApplyFiltersIntent.planVoiceEndpoint(text)
        if plan.cancelInFlight {
            cancelInFlightVoiceIntent()
        }
        switch plan.action {
        case .none:
            return
        case .recommend(let utterance):
            if applyNamedLookLocally(utterance, source: "voice") { return }
            // Pass utterance as Recommend message so server look-force (monoInk @ 0.55) sees B&W.
            voiceIntentTask = Task { await runRecommend(messageOverride: utterance) }
        case .optimize:
            // Default mic path: Auto Optimize → applyPhoneTargets (PR #11); AO Pass 2 keeps autoApplyLook false.
            voiceIntentTask = Task { await runOptimize(trigger: "voice") }
        }
    }

    /// Cancel prior voice-driven Recommend/AO so a later utterance replaces (e.g. warm → B&W).
    private func cancelInFlightVoiceIntent() {
        voiceIntentTask?.cancel()
        voiceIntentTask = nil
        if optimizer.phase.isRunning {
            optimizer.clear()
        }
        if isRecommending {
            isRecommending = false
            recommendStreamStatus = nil
            recommendStreamPhase = nil
        }
    }

    private func refreshSceneFromViewfinder(auto: Bool = true) async {
        if auto {
            // Automatic probes never clobber text the user typed themselves.
            if !workspace.sceneNote.isEmpty && !workspace.sceneFromViewfinder { return }
            // One automatic caption per camera visit is enough — tab switches
            // must not re-sense or burn anything.
            if let last = lastSceneDescribeAt, Date().timeIntervalSince(last) < 30 { return }
        }
        describeTask?.cancel()
        lastSceneDescribeAt = Date()
        let task = Task { @MainActor in
            isDescribingScene = true
            defer { isDescribingScene = false }
            // Local only: caption from the on-device scene sensor.
            // No probe capture, no network — the Grok auto-upload is gone.
            var features = await SceneSensor.shared.current().features
            if await SceneSensor.shared.current().age > 1.0 {
                let metering = session.meteringSample()
                if let fresh = await SceneSensor.shared.refreshNow(metering: metering, note: workspace.sceneNote) {
                    features = fresh
                }
            }
            let caption = SceneChipText.make(features: features)
            // Never clobber live STT / typed note while mic is active.
            if case .recording = voice.phase { return }
            if case .uploading = voice.phase { return }
            if case .requestingPermission = voice.phase { return }
            if workspace.sceneNote.isEmpty || workspace.sceneFromViewfinder {
                workspace.sceneNote = caption
                workspace.sceneFromViewfinder = true
            }
        }
        describeTask = task
        await task.value
    }

    private func runOptimize(trigger: String = "manual", parentRunId: String? = nil, alsoTryRecipeId: String? = nil) async {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        // Quota exhausted (not Pro/unlimited): paywall + visible error/toast — never silent.
        // Quota counts successful optimizes only; free_quota_hit is tracked by presentHardPaywall.
        guard canOptimize else {
            // Automatic runs never surface the hard gate.
            guard trigger == "manual" || trigger == "voice" || trigger == "deep_link" else { return }
            print("[AO] tap → paywall (quota exhausted)")
            entitlements.presentHardPaywall(trigger: "free_quota", force: true)
            optimizer.phase = .error("Free Peek limit reached — upgrade for more")
            presentChromeToast("Free Peek limit — see Pro")
            Analytics.shared.track("auto_optimize_fail", props: ["error_code": "quota", "error_class": "quota", "path": "camera_tap", "trigger": trigger])
            return
        }
        if optimizer.phase.isRunning {
            print("[AO] tap ignored — already running phase=\(optimizer.phase.statusCopy)")
            return
        }
        print("[AO] tap → run sceneNoteChars=\(workspace.sceneNote.count)")
        let pin = AutoOptimizeController.recipePin(
            alsoTry: alsoTryRecipeId,
            staged: router.stagedRecipeId,
            applied: session.appliedRecipeId,
            aoChosen: optimizer.chosenRecipeId)
        await optimizer.run(
            session: session,
            entitlements: entitlements,
            preferStagedRecipeId: pin?.recipeId,
            pinReason: pin?.reason.rawValue,
            sceneNote: workspace.sceneNote,
            elevationDegrees: horizon.isAvailable ? horizon.cameraElevationDegrees : nil,
            handShake: horizon.isAvailable ? horizon.handShakeRadPerSec : nil,
            isTripodSteady: horizon.isAvailable ? horizon.isTripodSteady : nil,
            trigger: trigger,
            parentRunId: parentRunId
        )
        // applyFeedbackToken / phase drive burst, toast, or error pill — never silent.
        if case .ready = optimizer.phase {
            let title = optimizer.chosenRecipeTitle ?? session.appliedRecipeTitle ?? "recipe"
            print("[AO] ready recipe=\(title) diffs=\(optimizer.coreDiffs.count)")
            // Query applied — clear the box for the next one (user-initiated runs only).
            if trigger == "manual" || trigger == "voice" { workspace.sceneNote = "" }
            // Soft Pro nudge once after first success — never blocks the result.
            entitlements.presentSoftNudgeIfNeeded(trigger: "post_first_optimize")
            if session.activeCreativeLook != nil {
                presentLookToastIfNeeded()
            }
        } else if case .error(let msg) = optimizer.phase {
            // Failure: original preserved, button reads "Try Auto Optimize", no paywall.
            print("[AO] error \(msg)")
        }
    }

    private func undoOptimize() {
        comparingOriginal = false
        optimizer.undo(session: session)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        presentChromeToast("Original restored")
    }

    /// Guided first win: the first capture in a new install auto-runs the local optimizer once
    /// (not on camera open). Skipped after a prior undo / opt-out or while anything is running.
    /// Workstream B: readiness is DERIVED from session + optimizer state —
    /// no separate mutable flags (see CaptureReadiness.swift).
    private var captureReadiness: CaptureReadiness {
        let optimizerReady: Bool = {
            if case .ready = optimizer.phase { return true }
            return false
        }()
        return CaptureReadinessDerivation.derive(CaptureReadinessInputs(
            sessionRunning: session.isRunning,
            optimizerRunning: optimizer.phase.isRunning,
            optimizerReady: optimizerReady,
            optimizerResultValid: optimizer.lastRunId != nil,
            isCapturing: isCapturing
        ))
    }

    /// Workstream A (treatment arm only): once the camera is running and all
    /// safety gates pass, offer the dismissible pre-capture guidance. The
    /// control arm never reaches the card — its post-capture flow below is
    /// unchanged. Runs from the launch `.task`, never on every appearance.
    private func maybeOfferPreCaptureGuidance() async {
        let experiment = FirstPhotoExperiment.live()
        experiment.recordFirstAppOpenIfNeeded()
        let defaults = UserDefaults.standard
        let hasPriorActivation =
            defaults.bool(forKey: PushNotificationManager.hasCompletedFirstCaptureKey)
            || defaults.bool(forKey: PushNotificationManager.hasCompletedFirstAutoOptimizeKey)
        let gates = FirstPhotoExperiment.CameraGateInputs(
            sessionRunning: session.isRunning,
            isBackgrounded: false,
            isLensTransitioning: false,
            isCapturing: isCapturing,
            optimizerRunning: optimizer.phase.isRunning
        )
        guard experiment.canStartPreoptimize(
            gates: gates,
            hasPriorActivation: hasPriorActivation,
            userUndid: defaults.bool(forKey: AutoOptimizeController.userUndidKey)
        ) else { return }
        experiment.markGuidanceShown()
        showFirstPhotoGuidance = true
    }

    /// Guidance "Optimize this shot": runs the existing pipeline with the
    /// guided trigger. Never surfaces a hard paywall (runOptimize only gates
    /// manual/voice/deep_link triggers) and never blocks the shutter; quota
    /// is consumed only on success, by the controller, as before.
    private func startGuidedPreoptimize() {
        showFirstPhotoGuidance = false
        // Prevent the post-capture control-path auto-run from double-firing.
        FirstWinAutoRun.markAttempted()
        Task {
            await runOptimize(trigger: "pre_capture_guided")
            let experiment = FirstPhotoExperiment.live()
            let runId = optimizer.lastRunId ?? ""
            // Emitted post-run so both events carry the real run_id; the pair
            // is adjacent in the stream (see docs/activation-experiments.md).
            experiment.markPreoptimizeStarted(runId: runId)
            let success: Bool = {
                if case .ready = optimizer.phase { return true }
                return false
            }()
            experiment.markPreoptimizeCompleted(runId: runId, success: success)
        }
    }

    private func maybeAutoRunFirstOptimize(isFirstCapture: Bool) async {
        guard isFirstCapture else { return }
        guard FirstWinAutoRun.shouldRun(
            isFirstCapture: isFirstCapture,
            isEligible: FirstWinAutoRun.isEligible,
            appliedRecipeId: session.appliedRecipeId,
            isGuidedArm: FirstPhotoExperiment.live().isGuidedArm
        ) else { return }
        guard !optimizer.phase.isRunning, !isRecommending, canOptimize, session.isRunning else { return }
        FirstWinAutoRun.markAttempted()
        await runOptimize(trigger: "auto_first_capture")
    }

    private func dismissPostSaveCard(action: String) {
        withAnimation(.easeOut(duration: 0.18)) { postSaveCard = nil }
        Analytics.shared.track("post_save_card_action", props: ["action": action])
    }

    /// Live chrome copy while Recommend SSE is in flight (nil when idle).
    private var recommendChromeStatus: String? {
        guard isRecommending else { return nil }
        if let s = recommendStreamStatus, !s.isEmpty { return s }
        return "Matching a recipe…"
    }

    /// Hide dead-end “not available” / “guidance only” banners after Recommend; keep dial clamps.
    /// Coach recommend from viewfinder frame and/or scene note.
    /// Uses `recommendStream` for live status; falls back to non-stream `recommend` if SSE fails to start.
    /// Apply writes recipe + phoneTargets via applyPhoneTargets (same as AO) from the result sheet.
    /// - Parameter messageOverride: when set (voice APPLY-FILTERS), sent as Recommend `message`
    ///   instead of the full Scene note so server look-force + intent use last utterance only.
    private func runRecommend(messageOverride: String? = nil) async {
        recommendError = nil
        recommendResult = nil
        recommendStreamStatus = "Matching a recipe…"
        recommendStreamPhase = nil
        isRecommending = true
        defer {
            isRecommending = false
            recommendStreamStatus = nil
            recommendStreamPhase = nil
        }

        let note = workspace.sceneNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let override = messageOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        var jpeg: Data?
        do {
            try Task.checkCancellation()
            let raw = try await session.captureProbeFrame()
            try Task.checkCancellation()
            if let img = UIImage(data: raw), let c = APIClient.compressForVision(img) {
                jpeg = c
            } else if !raw.isEmpty {
                jpeg = raw
            }
        } catch is CancellationError {
            return
        } catch {
            // Soft-fail probe; may still recommend from scene note alone.
        }

        let hadHeldFrame = jpeg != nil
        let fromVoice = !(override?.isEmpty ?? true)
        Analytics.shared.track("recommend_cta_tap", props: [
            "surface": "camera",
            "source": fromVoice ? "voice_endpoint" : "shutter_row",
            "had_held_frame": hadHeldFrame ? "true" : "false",
        ])

        let message: String
        if let override, !override.isEmpty {
            message = override
        } else if !note.isEmpty {
            message = note
        } else if jpeg != nil {
            message = "From viewfinder"
        } else {
            recommendError = "Add a scene note or enable the camera"
            showRecommendResult = true
            return
        }

        let streamStarted = RecommendStreamStartFlag()
        let epoch = recommendEpoch
        do {
            try Task.checkCancellation()
            let response = try await APIClient.shared.recommendStream(
                message: message,
                favorites: Array(entitlements.favoriteIds),
                imageJPEGData: jpeg
            ) { event in
                streamStarted.mark()
                // Deliver on main without waiting for the SSE read task to finish (see RecommendStreamEvent note).
                if Thread.isMainThread {
                    applyRecommendStreamEvent(event)
                } else {
                    DispatchQueue.main.async {
                        applyRecommendStreamEvent(event)
                    }
                }
            }
            try Task.checkCancellation()
            // "Reset camera" while matching: drop the late result.
            guard recommendEpoch == epoch else { return }
            recommendResult = response
            recommendError = nil
            // Prefer auto-apply so the viewfinder changes immediately (autoApplyLook: true; no schema change).
            // Server #119 may force monoInk @ 0.55 for B&W utterances.
            if let recipe = response.preset ?? BundledPresets.recipe(id: response.resolvedPresetId ?? "") {
                applyRecommendToCamera(recipe: recipe, response: response, message: message)
            } else {
                // Look-only payload (no recipe) — still auto-apply creativeLook onto finder.
                applyRecommendLookOnly(response: response, message: message)
            }
            assertApplyFiltersLook(message: message, response: response)
            // Query applied — clear the box for the next one.
            workspace.sceneNote = ""
            // Voice auto-apply: toast look name; skip result sheet so no second tap.
            if fromVoice, session.activeCreativeLook != nil {
                showRecommendResult = false
            } else {
                showRecommendResult = true
            }
            await entitlements.refresh()
        } catch is CancellationError {
            return
        } catch let APIError.paywall(payload) {
            if entitlements.isPro {
                recommendError = ServerFeatureCopy.offlineMessage
            } else {
                recommendError = payload.error ?? "Free Peek limit reached. Upgrade to Pro."
                entitlements.presentHardPaywall(trigger: "recommend_quota", force: true)
            }
            showRecommendResult = true
            await entitlements.refresh()
        } catch let APIError.missingKey(msg) {
            recommendError = msg
            showRecommendResult = true
        } catch {
            if streamStarted.value {
                recommendError = ServerFeatureCopy.userFacing(error, isPro: entitlements.isPro)
                showRecommendResult = true
                return
            }
            // Stream failed to start — fall back to non-stream recommend.
            recommendStreamStatus = "Matching a recipe…"
            do {
                try Task.checkCancellation()
                let response = try await APIClient.shared.recommend(
                    message: message,
                    favorites: Array(entitlements.favoriteIds),
                    imageJPEGData: jpeg
                )
                try Task.checkCancellation()
                recommendResult = response
                recommendError = nil
                if let recipe = response.preset ?? BundledPresets.recipe(id: response.resolvedPresetId ?? "") {
                    applyRecommendToCamera(recipe: recipe, response: response, message: message)
                } else {
                    applyRecommendLookOnly(response: response, message: message)
                }
                assertApplyFiltersLook(message: message, response: response)
                // Query applied — clear the box for the next one.
                workspace.sceneNote = ""
                if fromVoice, session.activeCreativeLook != nil {
                    showRecommendResult = false
                } else {
                    showRecommendResult = true
                }
                await entitlements.refresh()
            } catch is CancellationError {
                return
            } catch let APIError.paywall(payload) {
                if entitlements.isPro {
                    recommendError = ServerFeatureCopy.offlineMessage
                } else {
                    recommendError = payload.error ?? "Free Peek limit reached. Upgrade to Pro."
                    entitlements.presentHardPaywall(trigger: "recommend_quota", force: true)
                }
                showRecommendResult = true
                await entitlements.refresh()
            } catch let APIError.missingKey(msg) {
                recommendError = msg
                showRecommendResult = true
            } catch {
                recommendError = ServerFeatureCopy.userFacing(error, isPro: entitlements.isPro)
                showRecommendResult = true
            }
        }
    }


    /// When Recommend returns creativeLook without a resolvable recipe, still bake onto finder.
    private func applyRecommendLookOnly(response: RecommendResponse, message: String? = nil) {
        guard let targets = mergeCreativeLook(response: response, message: message),
              targets.creativeLook != nil || response.creativeLook != nil || ApplyFiltersIntent.forcedLook(for: message ?? "") != nil else { return }
        let forced = ApplyFiltersIntent.forcedLook(for: message ?? "") != nil
        if entitlements.canApplyDials {
            Task { @MainActor in
                _ = await session.applyPhoneTargets(targets, autoApplyLook: true)
                if forced { session.markActiveLookOwner(.forced) }
            }
        } else if let look = targets.creativeLook ?? response.creativeLook {
            session.setActiveLook(look, owner: forced ? .forced : .auto)
        }
        session.suppressDeadEndClampMessages()
        if session.activeCreativeLook != nil {
            optimizer.suggestedLook = nil
        }
        presentLookToastIfNeeded()
    }

    private func presentLookToastIfNeeded() {
        guard let look = session.activeCreativeLook else { return }
        let copy = "Look · \(look.displayName)"
        lookToast = copy
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if lookToast == copy { lookToast = nil }
        }
    }

    /// Client matched APPLY-FILTERS but server returned no creativeLook — never silent no-op.
    /// B&W is covered by client forcedLook (parity with server #119) so skip the toast when we force.
    private func assertApplyFiltersLook(message: String, response: RecommendResponse) {
        guard ApplyFiltersIntent.matches(message) else { return }
        if ApplyFiltersIntent.resolvedLook(from: response) != nil { return }
        if ApplyFiltersIntent.forcedLook(for: message) != nil { return }
        recommendError = ApplyFiltersIntent.missingLookMessage
        presentChromeToast(ApplyFiltersIntent.missingLookMessage)
        Analytics.shared.track("apply_filters_missing_look", props: [
            "surface": "camera",
            "message_chars": "\(message.count)",
        ])
    }

    /// Merge phoneTargets.creativeLook ← top-level ← B&W force (client parity with server #119).
    private func mergeCreativeLook(response: RecommendResponse?, message: String?) -> PhoneTargets? {
        ApplyFiltersIntent.mergeCreativeLook(response: response, message: message)
    }

    /// Apply Recommend recipe + phoneTargets + creativeLook onto the live viewfinder (dials + bake path).
    private func applyRecommendToCamera(recipe: Recipe, response: RecommendResponse?, message: String? = nil) {
        let targets = mergeCreativeLook(response: response, message: message)
        let canApplyDials = entitlements.canApplyDials
        // Forced look (APPLY-FILTERS / named look) wins over selfie-aware AO later this session.
        let forced = ApplyFiltersIntent.forcedLook(for: message ?? "") != nil
        // The recipe apply is async and starts from a clean baseline, so the
        // response's dials and look go on after it.
        Task { @MainActor in
            if await session.apply(recipe: recipe) {
                if canApplyDials, let targets {
                    _ = await session.applyPhoneTargets(targets, autoApplyLook: true)
                    if forced { session.markActiveLookOwner(.forced) }
                } else if let look = targets?.creativeLook ?? response?.creativeLook {
                    // Free Peek may lock dials — still bake the look onto preview/still so the finder changes.
                    session.setActiveLook(look, owner: forced ? .forced : .auto)
                    if let lut = targets?.previewLUT, !lut.isEmpty {
                        session.previewLUTId = lut
                    }
                }
            }
            session.suppressDeadEndClampMessages()
            // Promote look onto AO chip state as active (not merely suggested).
            if session.activeCreativeLook != nil {
                optimizer.suggestedLook = nil
            }
            // e.g. "Look · Mono Ink" after B&W → monoInk @ 0.55 auto-apply (no second Apply tap).
            presentLookToastIfNeeded()
            Analytics.shared.track("recommend_applied", props: [
                "recipe_id": recipe.id,
                "has_look": session.activeCreativeLook != nil ? "true" : "false",
                "has_lut": session.previewLUTId != nil ? "true" : "false",
                "look_id": session.activeCreativeLook?.id ?? "",
            ])
        }
    }

    private func applyRecommendStreamEvent(_ event: RecommendStreamEvent) {
        switch event {
        case .phase(let phase):
            recommendStreamPhase = phase
            if let copy = RecommendStreamEvent.statusCopy(forPhase: phase) {
                recommendStreamStatus = copy
            } else if !phase.isEmpty, phase != "done", phase != "error" {
                recommendStreamStatus = phase.replacingOccurrences(of: "_", with: " ").capitalized + "…"
            }
        case .status(let message):
            recommendStreamStatus = message
        case .error(let message, _):
            recommendError = message
        case .reasoning, .content, .result:
            break
        }
    }

    private func takePhoto() async {
        guard !isCapturing else { return }
        if captureReadiness.isOptimizedCaptureReady {
            Analytics.shared.track("capture_ready_shutter_tap", props: [
                "run_id": optimizer.lastRunId ?? "",
            ])
        }
        isCapturing = true
        optimizer.isUserCaptureInFlight = true
        captureError = nil
        dismissSceneKeyboard()
        // Shutter → bake → Photos save must finish even if the app backgrounds in between
        // (the bake runs off main now, so the UI stays live and a home swipe can land mid-shot).
        let backgroundTask = BackgroundTaskAssertion(name: "capture-save")
        defer { backgroundTask.end() }

        // Immediate shutter press: scale + medium impact (don't wait for AVCapture).
        withAnimation(.easeOut(duration: 0.07)) { shutterPressScale = 0.86 }
        let medium = UIImpactFeedbackGenerator(style: .medium)
        medium.prepare()
        medium.impactOccurred()

        do {
            let metadata = ProTuneCaptureMetadata.snapshot(
                session: session,
                optimizer: optimizer,
                scenePrompt: workspace.sceneNote
            )
            let data = try await session.capturePhoto(metadata: metadata)
            // Refresh the finder last-photo thumbnail.
            if let img = UIImage(data: data) { workspace.lastCaptureImage = img }
            workspace.lastCaptureJPEG = data
            workspace.lastCaptureIsVideo = false
            LastCaptureStore.shared.saveStill(data)
            // Unlock shutter ASAP — feedback overlays must not gate the next shot.
            isCapturing = false
            optimizer.isUserCaptureInFlight = false
            withAnimation(.spring(response: 0.28, dampingFraction: 0.52)) {
                shutterPressScale = 1.0
            }
            // Unmissable viewfinder flash + freeze on every successful capture return
            // (do NOT wait for Photos library write).
            playCaptureFeedback(jpeg: data)
            let isFirstCapture = !PushNotificationManager.shared.hasCompletedFirstCapture
            // Flags first capture, asks for notification permission if never asked,
            // and re-registers an existing grant.
            PushNotificationManager.shared.noteFirstSuccessfulCapture()
            let optimizedAtCapture: Bool = {
                if case .ready = optimizer.phase { return true }
                return false
            }()

            do {
                try await PhotoLibrarySaver.saveJPEG(data)
                Analytics.shared.track("capture_success", props: [
                    "source": "camera",
                    "is_first_capture": isFirstCapture ? "1" : "0",
                    "permission_state": "authorized",
                    "optimized": optimizedAtCapture ? "1" : "0",
                ])
                presentSavedChip()
                if optimizedAtCapture {
                    // At-most-once first-photo activation + the real result
                    // summary the paywall value arm may later show.
                    FirstPhotoExperiment.live().recordActivationIfNeeded()
                    let settingsCount = optimizer.coreDiffs.count
                    PaywallValueProof.record(
                        recipeTitle: optimizer.chosenRecipeTitle ?? session.appliedRecipeTitle,
                        appliedSettingsSummary: settingsCount > 0
                            ? "\(settingsCount) setting\(settingsCount == 1 ? "" : "s") applied by Auto Optimize"
                            : "Auto Optimize settings applied",
                        settingsCount: settingsCount
                    )
                }
                if optimizedAtCapture, PostSaveCelebration.shouldShow {
                    PostSaveCelebration.markShown()
                    let offer = !PushNotificationManager.shared.didAskPushPermission
                    postSaveCard = PostSaveCard.Model(
                        image: UIImage(data: data),
                        recipeTitle: Recipe.chromeTitle(
                            forStoredTitle: optimizer.chosenRecipeTitle ?? session.appliedRecipeTitle,
                            id: optimizer.chosenRecipeId ?? session.appliedRecipeId
                        ),
                        settingsCount: optimizer.coreDiffs.count,
                        lookName: session.activeCreativeLook?.displayName,
                        offerReminder: offer
                    )
                    Analytics.shared.track("post_save_card_view", props: ["offer_reminder": offer ? "1" : "0"])
                }
            } catch {
                // Capture already succeeded — keep flash/freeze; surface save error only.
                captureError = error.localizedDescription
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            // Saved (or failed): release the background assertion before the optional optimize.
            backgroundTask.end()
            await maybeAutoRunFirstOptimize(isFirstCapture: isFirstCapture)
        } catch {
            isCapturing = false
            optimizer.isUserCaptureInFlight = false
            withAnimation(.easeOut(duration: 0.15)) { shutterPressScale = 1.0 }
            captureError = error.localizedDescription
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    /// Full-bleed white flash + freeze of captured JPEG + heavy haptic.
    /// Runs on every successful `capturePhoto` return — never gated on Photos save.
    private func playCaptureFeedback(jpeg: Data) {
        captureFeedbackTask?.cancel()
        // Section D: the FINAL dial state is labeled at capture — the deferred
        // `optimize_dial_override` event fires here (or after 3 s of dial
        // inactivity, whichever comes first).
        optimizer.recordPendingOverrideLabel()
        // Section D: fire the armed opt-in bracket right after the user's own
        // capture (they're holding still on this scene) — before
        // takeRecentRunIdForCapture consumes the run id.
        bracketCapture.userCaptureDidComplete(session: session)
        // Outcome of the last optimize when the shutter lands within 30 s.
        if let runId = optimizer.takeRecentRunIdForCapture() {
            let secondsAfterReady = optimizer.lastRunDate
                .map { max(0, Int(Date().timeIntervalSince($0))) } ?? -1
            Analytics.shared.track("optimize_photo_captured", props: [
                "recipe_id": optimizer.chosenRecipeId ?? session.appliedRecipeId ?? "",
                "run_id": runId,
                "seconds_after_ready": "\(secondsAfterReady)",
            ])
            // Workstream B classification: this block only runs when the run
            // id was still consumable (not undone / flipped / reset — those
            // paths clear it), so the only split left is manual override.
            Analytics.shared.track("capture_after_optimize", props: [
                "run_id": runId,
                "classification": optimizer.isDirtyOverride ? "afterManualOverride" : "afterComplete",
                "seconds_after_ready": "\(secondsAfterReady)",
            ])
        }
        let freeze = UIImage(data: jpeg) ?? session.lastThumb
        // Heavy shutter thunk immediately — B20 deferred this until after library save.
        let heavy = UIImpactFeedbackGenerator(style: .heavy)
        heavy.prepare()
        heavy.impactOccurred(intensity: 1.0)

        // Snap flash + freeze on with zero animation so the blink cannot be skipped.
        var flashTxn = Transaction()
        flashTxn.disablesAnimations = true
        withTransaction(flashTxn) {
            showCaptureFlash = true
            captureFreezeImage = freeze
        }
        // Ensure a layout pass before we schedule fade — avoids clearing before first paint.
        captureFeedbackTask = Task { @MainActor in
            await Task.yield()
            try? await Task.sleep(nanoseconds: 180_000_000) // ~180ms solid white peak (was 80ms)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.16)) { showCaptureFlash = false }
            // Hold freeze so the still is readable (~550ms total).
            try? await Task.sleep(nanoseconds: 380_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) { captureFreezeImage = nil }
        }
    }

    /// Light non-modal confirmation — chrome stays out of the way of AO / Recommend.
    private func presentSavedChip() {
        savedChipTask?.cancel()
        withAnimation(.easeOut(duration: 0.14)) { showSavedChip = true }
        savedChipTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.18)) { showSavedChip = false }
        }
    }

    /// Return key on the scene field: same routing as a spoken utterance
    /// (look request → Recommend, anything else → Auto Optimize).
    private func submitSceneQuery() {
        dismissSceneKeyboard()
        let plan = ApplyFiltersIntent.planVoiceEndpoint(workspace.sceneNote)
        if plan.cancelInFlight {
            cancelInFlightVoiceIntent()
        }
        switch plan.action {
        case .none:
            return
        case .recommend(let utterance):
            if applyNamedLookLocally(utterance, source: "scene_field") { return }
            voiceIntentTask = Task { await runRecommend(messageOverride: utterance) }
        case .optimize:
            voiceIntentTask = Task { await runOptimize(trigger: "manual") }
        }
    }

    /// Named look ("black and white", "moody", …) → bake it onto the finder right away.
    /// No Recommend round trip: the look is already known, and waiting on the server meant
    /// a slow / failed / over-quota request left the finder unchanged.
    /// Returns false when the utterance names no look or dials are locked (server path decides).
    private func applyNamedLookLocally(_ utterance: String, source: String) -> Bool {
        guard entitlements.canApplyDials,
              var look = ApplyFiltersIntent.forcedLook(for: utterance) else { return false }
        // Asked-for B&W means no colour left — the default 0.55 blend still reads as colour.
        if look.id == "monoInk" { look.intensity = 1 }
        session.setActiveLook(look, owner: .forced)
        optimizer.dismissSuggestedLook()
        optimizer.markDirty(session: session)
        Analytics.shared.track("look_applied", props: ["look_id": look.id, "source": source])
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        presentLookToastIfNeeded()
        // Query applied — clear the box for the next one.
        workspace.sceneNote = ""
        return true
    }

    /// Scene field focused or the software keyboard still covering the finder.
    /// Any of these signals hides the right-hand look rail.
    private var sceneKeyboardActive: Bool {
        sceneKeyboardLatched || FinderChromeLayout.sceneKeyboardActive(
            fieldFocused: sceneFieldFocused || sceneFieldEditing,
            keyboardVisible: keyboardVisible,
            keyboardHeight: keyboardHeight
        )
    }

    /// Lift the bottom chrome above the keyboard. If the field is editing but
    /// the keyboard frame has not arrived yet, keep a thumb-height pad so the
    /// shutter and Photo/Video row are not left under the keys.
    private func keyboardLift(safeBottom: CGFloat) -> CGFloat {
        keyboardLift(safeBottom: safeBottom, keyboardHeight: keyboardHeight, keyboardLatched: sceneKeyboardLatched)
    }

    private func keyboardLift(safeBottom: CGFloat, keyboardHeight: CGFloat, keyboardLatched: Bool) -> CGFloat {
        FinderChromeLayout.keyboardLift(
            keyboardHeight: keyboardHeight,
            safeBottom: safeBottom,
            keyboardActive: keyboardLatched || sceneKeyboardActive
        )
    }

    private func dismissSceneKeyboard() {
        sceneFieldFocused = false
        sceneFieldEditing = false
        sceneKeyboardLatched = false
        keyboardVisible = false
        keyboardHeight = 0
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func switchMediaMode(_ mode: MediaMode) {
        workspace.finderMediaMode = mode
        Task {
            await session.setMediaMode(mode)
            workspace.finderMediaMode = session.mediaMode
            // A failed session reconfigure reverts the mode. Surface
            // that error so a Video tap does not look like a miss.
            if session.mediaMode != mode {
                captureError = session.errorMessage ?? "Could not switch to \(mode.label)."
            } else {
                captureError = nil
            }
        }
    }

    private func consumePendingAutoOptimizeIfNeeded() async {
        guard router.consumePendingAutoOptimize() else { return }
        guard session.auth == .authorized else {
            // Re-stage so we retry after camera auth.
            router.pendingAutoOptimize = true
            return
        }
        // Never start the camera from a deep link while backgrounded or off-tab;
        // re-stage so the next appear / foreground picks it up.
        guard CameraLifecyclePolicy.Phase(scenePhase) != .background, isCameraTabVisible else {
            router.pendingAutoOptimize = true
            return
        }
        if !session.isRunning {
            await startCameraPipeline()
        }
        guard session.isRunning else { return }
        await runOptimize(trigger: "deep_link")
    }

    // MARK: - Capture lifecycle (scene phase / tab visibility)

    private var isCameraTabVisible: Bool {
        isCameraOnScreen && router.selectedTab == .camera
    }

    /// Starts capture + motion + scene sensing. Safe to call repeatedly
    /// (`CameraSession.start()` is idempotent). If the app backgrounds or the
    /// tab goes away while the start is in flight, `pauseCameraPipeline()`
    /// has already invalidated it — we don't arm the sensors afterwards.
    private func startCameraPipeline() async {
        let wasRunning = session.isRunning
        await session.start()
        // A fresh start reset the device to continuous AE/AF (P0 build 78):
        // the last run's exposure status no longer describes the finder.
        if session.isRunning, !wasRunning { optimizer.handleSessionRestarted() }
        guard CameraLifecyclePolicy.shouldRun(
            scenePhase: CameraLifecyclePolicy.Phase(scenePhase),
            isCameraTabVisible: isCameraTabVisible,
            permission: session.auth,
            isCurrentlyRunning: session.isRunning
        ) else { return }
        horizon.start()
        // Pass 1 ML: feed video frames to the scene sensor.
        session.frameConsumer = { buffer, timestamp in
            Task { await SceneSensor.shared.ingestFrame(buffer, at: timestamp) }
        }
        await SceneSensor.shared.start()
        await SceneSensor.shared.setVisible(true)
        // Pay Vision's one-time model load now, in the background, so the
        // first Auto Optimize tap doesn't eat it inside its inference stage.
        // Once per process: no-op if launch already started warmup, on
        // camera re-entry, and when thermal state skips classification.
        // Does not block the first frame or the shutter.
        VisionWarmup.warmUpIfNeeded()
        // Remote config: refresh the recipe scorer's weights for the runs
        // ahead (validated, disk-cached, bundled fallback — see
        // docs/remote-config.md). Once per process, fire-and-forget; a
        // failed fetch changes nothing and never blocks the pipeline.
        ScorerWeightsStore.shared.refreshIfNeeded()
        // Phase 2: probe-JPEG fallback for refreshNow when no video
        // frames have arrived (session interruption / lens switch).
        await SceneSensor.shared.setProbeProvider { [weak session] in
            guard let session else { throw CameraSession.CamError.noFrame }
            return try await session.captureProbeFrame()
        }
    }

    /// Stops capture (on the session queue), mic + audio session, motion and
    /// scene sensing, and cancels camera-bound tasks. Idempotent.
    private func pauseCameraPipeline() {
        voice.suspendForBackground()
        describeTask?.cancel()
        voiceIntentTask?.cancel()
        Task { await SceneSensor.shared.setVisible(false) }
        // An in-flight AO run / Pass 2 refine must not keep writing custom
        // exposure across the stop → restart (P0 build 78).
        optimizer.handleSessionPaused()
        if session.isRecording || session.movieOutput.isRecording
            || session.isFinishingRecording || videoSaveTask != nil {
            Task {
                await finishRecordingAndSave()
                session.stop()
                horizon.stop()
            }
            return
        }
        session.stop()
        horizon.stop()
    }

    private func handleScenePhase(_ phase: CameraLifecyclePolicy.Phase) {
        if phase == .active {
            // Permission may have changed in Settings; never prompt here.
            session.refreshAuthWithoutPrompt()
        }
        if !CameraLifecyclePolicy.shouldKeepMic(scenePhase: phase, isCameraTabVisible: isCameraTabVisible) {
            voice.suspendForBackground()
            voiceIntentTask?.cancel()
        }
        switch CameraLifecyclePolicy.decision(
            phase: phase,
            isCameraTabVisible: isCameraTabVisible,
            permission: session.auth
        ) {
        case .run:
            Task {
                await startCameraPipeline()
                await consumePendingAutoOptimizeIfNeeded()
            }
        case .stop:
            pauseCameraPipeline()
        case .keep:
            break
        }
    }

    private func applyStagingIfNeeded() {
        guard let id = router.stagedRecipeId,
              let recipe = BundledPresets.recipe(id: id) else { return }
        // Recipe switch via Library shortly after an optimize — outcome of that run.
        if id != optimizer.chosenRecipeId,
           let runId = optimizer.lastRunId,
           let at = optimizer.lastRunDate,
           Date().timeIntervalSince(at) <= 30 {
            Analytics.shared.track("optimize_recipe_switched", props: [
                "from_recipe_id": optimizer.chosenRecipeId ?? "",
                "to_recipe_id": id,
                "source": "library",
                "run_id": runId,
            ])
        }
        if router.pendingApply {
            let stagedTargets = router.stagedPhoneTargets
            router.stagedPhoneTargets = nil
            router.pendingApply = false
            Task { @MainActor in
                if await session.apply(recipe: recipe), let targets = stagedTargets {
                    // Ask / Recommend Apply → bake look immediately (same as runRecommend).
                    _ = await session.applyPhoneTargets(targets, autoApplyLook: true)
                }
            }
        } else {
            session.appliedRecipeId = recipe.id
            session.appliedRecipeTitle = recipe.title
        }
    }

    private func floatingIcon(
        _ system: String,
        accessibility: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.body.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .background(Circle().fill(Color.black.opacity(0.35)))
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)
        .contentShape(Circle())
        .accessibilityLabel(accessibility ?? system)
    }

    private func mediaModePicker(mediaMode: MediaMode) -> some View {
        let canSwitch = VideoCapturePolicy.canSwitchMediaMode(
            isRecording: session.isRecording,
            isFinishing: session.isFinishingRecording
        )
        return HStack(spacing: 0) {
            ForEach(MediaMode.allCases) { mode in
                Button {
                    guard canSwitch else { return }
                    switchMediaMode(mode)
                } label: {
                    Text(mode.label.uppercased())
                        .font(AppTheme.overline())
                        .foregroundStyle(mediaMode == mode ? AppTheme.ink : AppTheme.inkSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: FinderChromeLayout.mediaModeMinHit)
                        .contentShape(Rectangle())
                        .background(
                            Capsule()
                                .fill(mediaMode == mode ? Color.white.opacity(0.16) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSwitch)
                .opacity(canSwitch ? 1 : 0.55)
                .accessibilityLabel(mode.label)
                .accessibilityIdentifier("camera.mediaMode.\(mode.rawValue)")
                .accessibilityAddTraits(mediaMode == mode ? .isSelected : [])
            }
        }
        .padding(3)
        .frame(width: FinderChromeLayout.mediaModeInlineWidth)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.45))
                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
        )
        .opacity(canSwitch ? 1 : 0.55)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Photo or video")
    }

    private func handleShutter() async {
        switch VideoCapturePolicy.shutterAction(mode: workspace.finderMediaMode, isRecording: session.isRecording) {
        case .takePhoto:
            await takePhoto()
        case .startRecording:
            await startVideoRecording()
        case .stopRecording:
            guard !session.isFinishingRecording else { return }
            await finishRecordingAndSave()
        }
    }

    private func startVideoRecording() async {
        guard !session.isRecording, !session.isFinishingRecording else { return }
        if case .recording = voice.phase { voice.cancel() }
        captureError = nil
        do {
            try await session.startRecording()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } catch {
            captureError = error.localizedDescription
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func finishRecordingAndSave() async {
        if let videoSaveTask {
            await videoSaveTask.value
            return
        }
        guard session.isRecording || session.movieOutput.isRecording else { return }
        let task = Task { @MainActor in
            await self.performVideoSave()
        }
        videoSaveTask = task
        await task.value
        videoSaveTask = nil
    }

    private func performVideoSave() async {
        isCapturing = true
        defer { isCapturing = false }
        let backgroundTask = BackgroundTaskAssertion(name: "video-save")
        defer { backgroundTask.end() }
        do {
            let url = try await session.stopRecording()
            // The finder thumbnail is now the recording. Drop the previous still so Edit
            // cannot open that photo while the viewer shows the video.
            workspace.lastCaptureIsVideo = true
            workspace.lastCaptureJPEG = nil
            LastCaptureStore.shared.markLatestVideo()
            if let thumb = await VideoLookBaker.thumbnail(url: url) {
                workspace.lastCaptureImage = thumb
                session.lastThumb = thumb
            }
            do {
                try await PhotoLibrarySaver.saveVideo(url)
                Analytics.shared.track("capture_success", props: [
                    "source": "camera",
                    "media": "video",
                    "permission_state": "authorized",
                ])
                presentSavedChip()
            } catch {
                captureError = error.localizedDescription
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            try? FileManager.default.removeItem(at: url)
        } catch {
            captureError = error.localizedDescription
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    private func cycleFlash() {
        if VideoCapturePolicy.usesTorchInsteadOfFlash(workspace.finderMediaMode) {
            session.setTorch(!session.torchOn)
            presentChromeToast(session.torchOn ? "Torch On" : "Torch Off")
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            return
        }
        session.flash = session.flash.next
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let mode = session.flash
        // Flash only fires on the next still (AVCapturePhotoSettings). Toast makes that obvious;
        // on the back camera, briefly pulse torch so “On” is also visible in the preview.
        switch mode {
        case .on:
            presentChromeToast("Flash On — next photo")
            session.pulseTorchForFlashPreview()
        case .auto:
            presentChromeToast("Flash Auto")
        case .off:
            presentChromeToast("Flash Off")
        }
    }

    private func flipCameraWithFeedback() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let goingFront = !session.isFront
        optimizer.resetForCameraFlip(session: session)
        session.flipCamera()
        presentChromeToast(goingFront ? "Front camera" : "Back camera")
    }

    /// "Reset camera" (··· menu + AE/AF LOCK badge): cancel in-flight AO /
    /// cloud refine / voice / Recommend, put the device back to defaults
    /// (`CameraSession.resetToDefaults`), and replace any status with a brief
    /// "Camera reset". Keeps front/back, grid, permissions, Pro and settings.
    private func resetCamera(source: String) {
        cancelInFlightVoiceIntent() // voice task + Recommend status + running AO
        recommendEpoch &+= 1
        optimizer.handleUserReset() // AO run, Pass 2 refine, selfie-auto ownership
        session.resetToDefaults(reason: source)
        router.clearStaging() // a staged recipe no longer pins the next AO run
        comparingOriginal = false
        drawerLookIntensity = CameraDefaults.lookIntensity
        captureError = nil
        lookToast = nil
        applyBurstTask?.cancel()
        appliedFeedbackTask?.cancel()
        withAnimation(reduceMotion ? nil : Animation.easeOut(duration: 0.15)) {
            showApplyBurst = false
            appliedFeedback = nil
            appliedFeedbackPillVisible = false
        }
        chromeToastTask?.cancel()
        chromeToast = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        UIAccessibility.post(notification: .announcement, argument: CameraDefaults.resetStatusCopy)
        resetStatusTask?.cancel()
        withAnimation(reduceMotion ? nil : Animation.easeOut(duration: 0.15)) { resetStatusVisible = true }
        resetStatusTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(CameraDefaults.resetStatusDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : Animation.easeIn(duration: 0.2)) { resetStatusVisible = false }
        }
    }

    private func presentChromeToast(_ message: String, seconds: Double = 1.4) {
        chromeToastTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { chromeToast = message }
        chromeToastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) { chromeToast = nil }
        }
    }

    /// Starts the transient applied moment; a newer one replaces (never stacks) it.
    private func presentAppliedFeedback(_ state: AppliedFeedbackState) {
        appliedFeedbackTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) {
            appliedFeedback = state
            appliedFeedbackPillVisible = state.pillTitle != nil
        }
        AppliedFeedbackHaptics.play(state.haptic)
        if let announcement = state.accessibilityAnnouncement {
            UIAccessibility.post(notification: .announcement, argument: announcement)
        }
        appliedFeedbackTask = Task { @MainActor in
            if state.pillTitle != nil {
                try? await Task.sleep(nanoseconds: UInt64(AppliedFeedbackState.pillDuration * 1_000_000_000))
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.25)) { appliedFeedbackPillVisible = false }
            }
            let remaining = state.totalDuration - (state.pillTitle != nil ? AppliedFeedbackState.pillDuration : 0)
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) { appliedFeedback = nil }
        }
    }

    private func presentApplyBurst() {
        applyBurstTask?.cancel()
        withAnimation(.easeOut(duration: 0.18)) { showApplyBurst = true }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        applyBurstTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.25)) { showApplyBurst = false }
        }
    }

    private func permissionCover(
        title: String,
        body: String,
        primary: String,
        primaryAction: @escaping () -> Void,
        secondary: String,
        secondaryAction: @escaping () -> Void
    ) -> some View {
        ZStack {
            AppTheme.cameraScrimStrong.ignoresSafeArea()
            VStack(alignment: .leading, spacing: AppTheme.space4) {
                Text(title)
                    .font(AppTheme.displayTitle())
                    .foregroundStyle(AppTheme.ink)
                Text(body)
                    .font(AppTheme.body())
                    .foregroundStyle(AppTheme.inkSecondary)
                Button(primary, action: primaryAction)
                    .buttonStyle(PrimaryButtonStyle(filled: true))
                Button(secondary, action: secondaryAction)
                    .font(AppTheme.bodySmMedium())
                    .foregroundStyle(AppTheme.inkSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            }
            .padding(AppTheme.space5)
        }
    }
}

struct CameraOverflowSheet: View {
    @Binding var showGrid: Bool
    var canTeach: Bool
    var recommendDisabled: Bool = false
    var isRecommending: Bool = false
    var isOptimizing: Bool = false
    var canUndo: Bool = false
    var onEdit: () -> Void
    var onLibrary: () -> Void
    var onCoach: () -> Void
    var onSettings: () -> Void
    var onDials: () -> Void
    var onTeach: () -> Void
    var onRecipes: () -> Void
    var onRecommend: () -> Void
    var onAutoOptimize: () -> Void
    var onUndo: (() -> Void)?
    var onVoice: () -> Void
    var onRefreshScene: () -> Void
    var onClearRecipe: (() -> Void)?
    var onResetCamera: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onEdit()
                    } label: {
                        Label("Edit", systemImage: "slider.horizontal.3")
                    }
                    Button {
                        onLibrary()
                    } label: {
                        Label("Library", systemImage: "books.vertical.fill")
                    }
                    Button {
                        onCoach()
                    } label: {
                        Label("Coach", systemImage: "text.bubble.fill")
                    }
                    Button {
                        onSettings()
                    } label: {
                        Label("Settings", systemImage: "gearshape.fill")
                    }
                }
                Section {
                    Button {
                        onAutoOptimize()
                    } label: {
                        HStack {
                            Label(
                                isOptimizing ? "Optimizing…" : "Auto Optimize",
                                systemImage: "bolt.fill"
                            )
                            if isOptimizing {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isOptimizing)
                    if let onUndo, canUndo {
                        Button {
                            onUndo()
                        } label: {
                            Label("Undo optimize", systemImage: "arrow.uturn.backward")
                        }
                    }
                    Button {
                        onResetCamera()
                    } label: {
                        Label("Reset camera", systemImage: "arrow.counterclockwise")
                    }
                    .accessibilityLabel("Reset camera")
                    .accessibilityHint("Returns exposure, focus, zoom, flash and look to defaults")
                    .accessibilityIdentifier("camera.overflow.resetCamera")
                    Button {
                        onVoice()
                    } label: {
                        Label("Voice describe scene", systemImage: "mic.fill")
                    }
                    Button {
                        onRefreshScene()
                    } label: {
                        Label("Refresh scene from viewfinder", systemImage: "arrow.clockwise")
                    }
                }
                Section {
                    Button("Controls…", action: onDials)
                    if canTeach {
                        Button("Why this? (Teach)", action: onTeach)
                    }
                    Button("Recipes", action: onRecipes)
                    Button {
                        onRecommend()
                    } label: {
                        HStack {
                            Label(
                                isRecommending ? "Matching…" : "Recommend recipe",
                                systemImage: "sparkles"
                            )
                            if isRecommending {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(recommendDisabled)
                    .accessibilityLabel("Recommend recipe")
                    Toggle("Rule of thirds grid", isOn: $showGrid)
                    if let onClearRecipe {
                        Button("Clear recipe", role: .destructive, action: onClearRecipe)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.bg)
            .navigationTitle("More")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct RecipePickerSheet: View {
    var onPick: (Recipe) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(BundledPresets.librarySections) { section in
                    Section(section.title) {
                        ForEach(section.recipes) { recipe in
                            Button { onPick(recipe) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(recipe.title).font(AppTheme.bodyMedium()).foregroundStyle(AppTheme.ink)
                                    Text(recipe.keySetting).font(AppTheme.monoSm()).foregroundStyle(AppTheme.inkSecondary)
                                }
                            }
                            .listRowBackground(AppTheme.surface)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.bg)
            .navigationTitle("Recipes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}


/// Coach recommend result from Camera lower-left Recommend (also ···).
/// Apply to Camera writes recipe dials + optional phoneTargets from JSON.
struct CameraRecommendResultSheet: View {
    let result: RecommendResponse?
    let errorText: String?
    var isLoading: Bool = false
    /// Live SSE status copy while matching (falls back to generic copy).
    var statusMessage: String? = nil
    var onApply: (Recipe) -> Void
    var onDismiss: () -> Void
    var onUpgrade: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var navigateRecipe: Recipe?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.space4) {
                    if isLoading && result == nil && (errorText == nil || errorText?.isEmpty == true) {
                        HStack(spacing: AppTheme.space3) {
                            ProgressView()
                            Text(statusMessage?.isEmpty == false ? statusMessage! : "Matching a recipe…")
                                .font(AppTheme.bodySm())
                                .foregroundStyle(AppTheme.inkSecondary)
                        }
                        .padding(AppTheme.space3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if let errorText, !errorText.isEmpty {
                        VStack(alignment: .leading, spacing: AppTheme.space2) {
                            Text(errorText)
                                .font(AppTheme.bodySm())
                                .foregroundStyle(AppTheme.inkSecondary)
                            if errorText.lowercased().contains("limit") || errorText.lowercased().contains("upgrade") {
                                Button("Upgrade · 7-day trial", action: onUpgrade)
                                    .buttonStyle(PrimaryButtonStyle(filled: true))
                            }
                        }
                        .padding(AppTheme.space3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: AppTheme.radiusMd, style: .continuous)
                                .fill(AppTheme.surface2)
                        )
                    }

                    if let r = result {
                        resultCard(r)
                    }
                }
                .padding(AppTheme.space4)
            }
            .background(AppTheme.bg.ignoresSafeArea())
            .navigationTitle("Recommendation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        onDismiss()
                        dismiss()
                    }
                }
            }
            .navigationDestination(item: $navigateRecipe) { recipe in
                RecipeDetailView(recipe: recipe)
            }
        }
    }

    @ViewBuilder
    private func resultCard(_ r: RecommendResponse) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.space3) {
            HStack(spacing: 6) {
                if r.vision == true {
                    Circle().fill(AppTheme.vision).frame(width: 6, height: 6)
                }
                Text(r.vision == true ? "From viewfinder" : "Recommendation")
                    .font(AppTheme.overline())
                    .tracking(0.8)
                    .foregroundStyle(AppTheme.inkTertiary)
            }

            let recipe = r.preset ?? BundledPresets.recipe(id: r.resolvedPresetId ?? "")
            if let recipe {
                Text(recipe.title)
                    .font(AppTheme.displayTitle())
                    .foregroundStyle(AppTheme.ink)
            }

            if let reason = r.reason {
                Text(reason)
                    .font(AppTheme.bodySm())
                    .foregroundStyle(AppTheme.inkSecondary)
            }

            HStack(spacing: AppTheme.space2) {
                if let recipe {
                    Button {
                        navigateRecipe = recipe
                    } label: {
                        Text("Open recipe")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle(filled: true))

                    Button {
                        onApply(recipe)
                        dismiss()
                    } label: {
                        Label("Apply to Camera", systemImage: "camera.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle(filled: true))
                }
                Button {
                    onDismiss()
                    dismiss()
                } label: {
                    Text("Try another")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle(filled: false))
            }
        }
        .padding(AppTheme.space4)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.radiusMd, style: .continuous)
                .fill(AppTheme.surface2)
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.radiusMd, style: .continuous)
                        .stroke(AppTheme.border, lineWidth: 1)
                )
        )
    }
}


/// Short-lived on-finder confirmation when Auto Optimize writes phoneTargets.
/// Lists before→after dial deltas, then collapses into BeforeAfterChip.
struct ApplyBurstBanner: View {
    let diffs: [AutoOptimizeController.DiffLine]

    private var visibleDiffs: [AutoOptimizeController.DiffLine] {
        CameraFinderReadout.meaningfulDiffs(diffs)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(AppTheme.accent)
                Text("Settings applied")
                    .font(AppTheme.bodySmMedium())
                    .foregroundStyle(AppTheme.ink)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(visibleDiffs.prefix(5)) { d in
                    HStack(spacing: 6) {
                        Text(d.label)
                            .font(AppTheme.overline())
                            .foregroundStyle(AppTheme.inkTertiary)
                            .frame(width: 52, alignment: .leading)
                        Text(d.before)
                            .font(AppTheme.monoSm())
                            .foregroundStyle(AppTheme.diffBefore)
                            .strikethrough()
                        Text("→")
                            .font(AppTheme.caption())
                            .foregroundStyle(AppTheme.inkTertiary)
                        Text(d.after)
                            .font(AppTheme.monoSm())
                            .foregroundStyle(AppTheme.diffAfter)
                        if d.clamped {
                            Text("clamped")
                                .font(AppTheme.overline())
                                .foregroundStyle(AppTheme.warn)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.radiusMd, style: .continuous)
                .fill(AppTheme.agentStatusBg)
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.radiusMd, style: .continuous)
                        .stroke(AppTheme.accent.opacity(0.55), lineWidth: 1.5)
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
        .accessibilityLabel(visibleDiffs.map { "\($0.label) \($0.before) to \($0.after)" }.joined(separator: ", "))
    }
}

/// Full-screen view of the most recent capture (pinch to zoom, tap ✕ to return to the finder).
private struct LastPhotoViewer: View {
    let image: UIImage
    var canEdit: Bool
    var onEdit: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(zoom * pinch)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .gesture(
                    MagnificationGesture()
                        .updating($pinch) { value, state, _ in state = value }
                        .onEnded { zoom = min(max(zoom * $0, 1), 5) }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeOut(duration: 0.2)) { zoom = zoom > 1 ? 1 : 2.5 }
                }
            HStack {
                if canEdit {
                    Button(action: onEdit) {
                        Text("Edit")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.white.opacity(0.18)))
                    }
                    .accessibilityLabel("Edit photo")
                    .accessibilityHint("Opens the chat editor for this photo")
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(12)
                        .background(Circle().fill(Color.white.opacity(0.18)))
                }
                .accessibilityLabel("Close")
            }
            .padding(16)
        }
    }
}

/// Thread-safe flag: true once any Recommend SSE event arrives (vs. fail-to-start).
final class RecommendStreamStartFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    var value: Bool {
        lock.lock(); defer { lock.unlock() }
        return started
    }
    func mark() {
        lock.lock(); started = true; lock.unlock()
    }
}

/// Height of the camera top chrome (incl. the safe-area top padding).
private struct TopChromeHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Height of the camera bottom chrome (scene, banners, shutter, Photo/Video).
private struct BottomChromeHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// UIKit observer for keyboard frames and text editing. SwiftUI FocusState and
/// view-level keyboard notifications can miss simulator and first-responder
/// transitions, which left the look rail up and the shutter under the keys.
private struct KeyboardChromeObserver: UIViewRepresentable {
    var onKeyboard: (_ height: CGFloat, _ visible: Bool) -> Void
    var onEditing: (_ editing: Bool) -> Void

    func makeUIView(context: Context) -> KeyboardChromeObserverView {
        let view = KeyboardChromeObserverView()
        view.onKeyboard = onKeyboard
        view.onEditing = onEditing
        return view
    }

    func updateUIView(_ uiView: KeyboardChromeObserverView, context: Context) {
        uiView.onKeyboard = onKeyboard
        uiView.onEditing = onEditing
    }
}

private final class KeyboardChromeObserverView: UIView {
    var onKeyboard: ((_ height: CGFloat, _ visible: Bool) -> Void)?
    var onEditing: ((_ editing: Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardFrameChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardDidShow(_:)), name: UIResponder.keyboardDidShowNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillHide), name: UIResponder.keyboardWillHideNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillHide), name: UIResponder.keyboardDidHideNotification, object: nil)
        center.addObserver(self, selector: #selector(editingBegan), name: UITextField.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(editingBegan), name: UITextView.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(editingEnded), name: UITextField.textDidEndEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(editingEnded), name: UITextView.textDidEndEditingNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func keyboardFrameChanged(_ note: Notification) {
        publishKeyboard(note, forceVisible: nil)
    }

    @objc private func keyboardDidShow(_ note: Notification) {
        publishKeyboard(note, forceVisible: true)
    }

    @objc private func keyboardWillHide() {
        DispatchQueue.main.async { self.onKeyboard?(0, false) }
    }

    @objc private func editingBegan() {
        DispatchQueue.main.async { self.onEditing?(true) }
    }

    @objc private func editingEnded() {
        DispatchQueue.main.async { self.onEditing?(false) }
    }

    private func publishKeyboard(_ note: Notification, forceVisible: Bool?) {
        let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
        let overlap = Self.overlapHeight(of: frame, in: window)
        // A frame change with no overlap is not a hide. Simulator keyboard
        // frames can miss the window while the keys are still on screen.
        if forceVisible == nil, overlap <= 1 { return }
        let visible = forceVisible ?? true
        DispatchQueue.main.async { self.onKeyboard?(overlap, visible) }
    }

    /// Keyboard frames are in screen coordinates. Intersect with the key window
    /// so a simulator frame that does not line up with `UIScreen.main.bounds`
    /// still reports the covered height.
    static func overlapHeight(of keyboardFrame: CGRect, in window: UIWindow?) -> CGFloat {
        guard let window else {
            let screen = UIScreen.main.bounds
            return max(0, screen.maxY - keyboardFrame.origin.y)
        }
        let converted = window.convert(keyboardFrame, from: window.screen.coordinateSpace)
        return max(0, window.bounds.intersection(converted).height)
    }
}
