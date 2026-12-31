import SwiftUI

@main
struct PhotoRecipesApp: App {
    @UIApplicationDelegateAdaptor(PhotoRecipesAppDelegate.self) private var appDelegate
    @StateObject private var appModel = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(OnboardingStore.completedKey) private var hasCompletedOnboarding = false

    #if DEBUG && targetEnvironment(simulator)
    init() { SimCamera.startIfRequested() }
    #endif

    var body: some Scene {
        WindowGroup {
            Group {
                if hasCompletedOnboarding {
                    MainTabView()
                } else {
                    OnboardingView {
                        // First session lands on the camera tab the moment onboarding
                        // completes. Pinned explicitly here rather than left to the
                        // router's initial default, so nothing staged during first
                        // launch (push attach, a deep link) can move the landing
                        // elsewhere. openCamera() selects the tab only — it does not
                        // stage a recipe or auto-start Auto Optimize.
                        appModel.cameraRouter.openCamera()
                        hasCompletedOnboarding = true
                    }
                }
            }
            .environmentObject(appModel.entitlements)
            .environmentObject(appModel.api)
            .environmentObject(appModel.storeKit)
            .environmentObject(appModel.cameraRouter)
            .environmentObject(appModel.cameraWorkspace)
            .environmentObject(appModel.editorSession)
            .environmentObject(appModel.push)
            .preferredColorScheme(.dark)
            // Paywall sheet is on MainTabView so it observes EntitlementsStore.
            .onOpenURL { url in
                appModel.push.handleOpenURL(url)
            }
            .task {
                await appModel.bootstrap()
            }
            // ATT: MetaEvents.requestTrackingIfNeeded on becomeActive (after onboarding).
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    appModel.push.noteAppLaunchReady(reason: "scene_active")
                    // Backup ATT trigger: the AppDelegate's applicationDidBecomeActive
                    // may not fire reliably on iOS 27. The scenePhase is the
                    // SwiftUI-equivalent signal.
                    MetaEvents.requestTrackingIfNeeded()
                }
            }
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    let api = APIClient.shared
    let entitlements: EntitlementsStore
    let storeKit: StoreKitManager
    let cameraRouter = CameraRouter()
    let cameraWorkspace = CameraWorkspace()
    let editorSession = EditorSessionStore()
    let push = PushNotificationManager.shared

    init() {
        // Before Analytics mints an anon id: installs that already have one (or finished
        // onboarding) predate the welcome window and keep the standard daily pool.
        let d = UserDefaults.standard
        FreeOptimizeQuota().ensureInstallDate(
            existingUser: d.string(forKey: "telemetry.anonId") != nil
                || d.bool(forKey: OnboardingStore.completedKey)
        )
        Analytics.shared.bootstrap()
        // Start Vision model compile at process launch, off the main thread,
        // so the first Auto Optimize tap is less likely to arrive while the
        // graphs are still cold. Camera startup does not wait on this.
        VisionWarmup.warmUpIfNeeded()
        let ents = EntitlementsStore(api: APIClient.shared)
        self.entitlements = ents
        self.storeKit = StoreKitManager(api: APIClient.shared, entitlements: ents)
        push.attach(router: cameraRouter)
        #if DEBUG && targetEnvironment(simulator)
        SimCamera.shared?.attach(router: cameraRouter, optimizer: cameraWorkspace.optimizer)
        #endif
        push.configure()
        // Do NOT request notification permission on cold open / onboarding.
        // The system prompt runs after first Auto Optimize or first capture, and
        // on launch catch-up for existing installs that already saw that value
        // but were never asked.
    }

    func bootstrap() async {
        async let entitlementsRefresh: () = entitlements.refresh()
        async let loadProducts: () = storeKit.loadProducts()
        async let refreshEntitlements: () = storeKit.refreshEntitlementsFromCurrentEntitlements()
        _ = await (entitlementsRefresh, loadProducts, refreshEntitlements)
        // If already authorized from a prior grant, re-register token (no prompt).
        await push.refreshAuthorizationStatus()
        await push.maybeCatchUpPushPermission(reason: "bootstrap")
    }
}
