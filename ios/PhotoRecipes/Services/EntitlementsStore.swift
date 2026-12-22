import Foundation
import SwiftUI

@MainActor
final class EntitlementsStore: ObservableObject {
    @Published private(set) var status: SubscriptionStatus = .freePeekDefault
    @Published private(set) var loading = false
    @Published var lastError: String?
    @Published var showPaywall = false
    /// Soft vs hard — soft is a nudge after first AO success; hard is quota gate.
    @Published var paywallMode: PaywallMode = .hard
    @Published var paywallTrigger: String = "unknown"

    enum PaywallMode: String {
        case soft
        case hard
    }

    private let api: APIClient
    private let cache: ProEntitlementCaching
    private let now: () -> Date
    private let favoritesKey = "favorites.recipeIds"
    private let checklistKeyPrefix = "checklist."
    private let softNudgeShownKey = "paywall.softNudgeShown"
    /// Set by a StoreKit-verified current entitlement this launch, or hydrated
    /// from the Keychain cache; survives server refreshes and offline failures.
    private(set) var storeKitVerified = false
    private var storeKitPlan: SubscriptionPlan?
    private var cachedProductId: String?
    private var cachedExpiresAt: Date?
    /// False until `Transaction.currentEntitlements` has finished iterating.
    private var storeKitScanCompleted = false
    /// Last explicit `/api/subscription-status` Pro flag, if a refresh succeeded.
    private var lastServerPro: Bool?

    @Published var favoriteIds: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(favoriteIds), forKey: favoritesKey)
        }
    }

    init(
        api: APIClient = .shared,
        cache: ProEntitlementCaching = KeychainProEntitlementCache.shared,
        now: @escaping () -> Date = { Date() }
    ) {
        self.api = api
        self.cache = cache
        self.now = now
        let stored = UserDefaults.standard.stringArray(forKey: favoritesKey) ?? []
        self.favoriteIds = Set(stored)
        hydrateFromCache()
    }

    var isPro: Bool { status.pro }

    /// Local StoreKit or cached Keychain Pro — on-device features must use this,
    /// never a server-confirm flag.
    var hasLocalPro: Bool { storeKitVerified || status.pro }

    /// Pro always; free users when server freePhoneTargetsEnabled is on (default true offline).
    var canApplyDials: Bool {
        if isPro { return true }
        return status.freePhoneTargetsEnabled ?? true
    }

    var hasFeltOptimizeValue: Bool {
        UserDefaults.standard.bool(forKey: PushNotificationManager.hasCompletedFirstAutoOptimizeKey)
    }

    private var softNudgeShown: Bool {
        get { UserDefaults.standard.bool(forKey: softNudgeShownKey) }
        set { UserDefaults.standard.set(newValue, forKey: softNudgeShownKey) }
    }

    /// Soft nudge once after first successful Auto Optimize (does not block camera).
    func presentSoftNudgeIfNeeded(trigger: String = "post_first_optimize") {
        guard !isPro else { return }
        guard hasFeltOptimizeValue else { return }
        guard !softNudgeShown else { return }
        softNudgeShown = true
        paywallMode = .soft
        paywallTrigger = trigger
        Analytics.shared.track("paywall_trigger", props: [
            "reason": trigger,
            "mode": "soft",
        ])
        // Let the Optimize result land (~2.5s) before the soft sheet.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !self.isPro else { return }
            self.showPaywall = true
        }
    }

    /// Opened from a lifecycle push the user tapped: soft (dismissable) sheet, Pro users skip.
    func presentPaywallFromPush() {
        guard !isPro else { return }
        paywallMode = .soft
        paywallTrigger = "push"
        showPaywall = true
        Analytics.shared.track("paywall_trigger", props: ["reason": "push", "mode": "soft"])
        PushAnalytics.shared.track(.paywallFromPush)
    }

    /// Hard paywall — Free Peek quota exhausted. Skip hard gate until they've felt AO value
    /// unless `force` (explicit Settings / Upgrade taps). Returns true if sheet presented.
    @discardableResult
    func presentHardPaywall(trigger: String, force: Bool = false) -> Bool {
        guard !isPro else { return false }
        if !force && !hasFeltOptimizeValue {
            // Don't hard-gate before first successful Optimize — toast/CTA elsewhere.
            Analytics.shared.track("paywall_trigger", props: [
                "reason": trigger,
                "mode": "deferred_no_value",
            ])
            return false
        }
        paywallMode = .hard
        paywallTrigger = trigger
        showPaywall = true
        Analytics.shared.track("paywall_trigger", props: [
            "reason": trigger,
            "mode": "hard",
        ])
        if trigger == "free_quota" || trigger.contains("quota") {
            let q = FreeOptimizeQuota()
            Analytics.shared.track("free_quota_hit", props: [
                "trigger": trigger,
                "quota_limit": "\(q.limit(serverDailyLimit: status.freeDailyLimit))",
                "quota_remaining": "\(q.remaining(serverDailyLimit: status.freeDailyLimit))",
                "successful_uses": "\(q.successfulUsesTotal)",
                "day_index": "\(q.dayIndex)",
                "welcome_window": q.inWelcomeWindow ? "1" : "0",
            ])
        }
        return true
    }

    /// paywall_view context (event contract): trigger, mode, had_success, quota state.
    var paywallViewProps: [String: String] {
        let q = FreeOptimizeQuota()
        return [
            "source": "ios_sheet",
            "paywall_trigger": paywallTrigger,
            "mode": paywallMode.rawValue,
            "had_success": hasFeltOptimizeValue ? "1" : "0",
            "quota_limit": "\(q.limit(serverDailyLimit: status.freeDailyLimit))",
            "quota_remaining": isPro ? "unlimited" : "\(q.remaining(serverDailyLimit: status.freeDailyLimit))",
            "successful_uses": "\(q.successfulUsesTotal)",
        ]
    }

    func refresh() async {
        loading = true
        lastError = nil
        defer { loading = false }
        do {
            let server = try await api.subscriptionStatus()
            lastServerPro = server.pro
            if server.pro {
                status = server
                persistCache(storeKitVerified: storeKitVerified)
                showPaywall = false
                return
            }
            // Server may lag IAP verify — never downgrade a StoreKit-verified entitlement
            // just because the server said not-pro. Server/web cache is not StoreKit-backed,
            // so an explicit not-pro response is allowed to downgrade it.
            if storeKitVerified {
                applyVerifiedPro(
                    plan: storeKitPlan ?? status.plan,
                    productId: cachedProductId,
                    expiresAt: cachedExpiresAt,
                    storeKitVerified: true
                )
                return
            }
            status = server
            clearCachedPro()
        } catch {
            lastError = error.localizedDescription
            // Keep last known / cached Pro so UI stays usable offline.
            // Do not promote a server/web cache to storeKitVerified.
            if cachedEntitlementIsActive() || storeKitVerified {
                applyVerifiedPro(
                    plan: storeKitPlan ?? status.plan,
                    productId: cachedProductId,
                    expiresAt: cachedExpiresAt,
                    storeKitVerified: storeKitVerified
                )
            }
        }
    }

    func toggleFavorite(_ id: String) {
        if favoriteIds.contains(id) {
            favoriteIds.remove(id)
        } else {
            favoriteIds.insert(id)
        }
    }

    func isFavorite(_ id: String) -> Bool {
        favoriteIds.contains(id)
    }

    // MARK: - Checklist (Pro-gated interactive)

    func checklistState(recipeId: String) -> [String: Bool] {
        guard let data = UserDefaults.standard.dictionary(forKey: checklistKeyPrefix + recipeId) as? [String: Bool] else {
            return [:]
        }
        return data
    }

    func setChecklistItem(recipeId: String, item: String, checked: Bool) {
        var map = checklistState(recipeId: recipeId)
        map[item] = checked
        UserDefaults.standard.set(map, forKey: checklistKeyPrefix + recipeId)
        objectWillChange.send()
    }

    /// StoreKit finished iterating `currentEntitlements` and found a live Pro transaction.
    func noteStoreKitActiveEntitlement() {
        storeKitScanCompleted = true
    }

    /// StoreKit finished iterating `currentEntitlements` with no live Pro product.
    /// Clears cached Pro only when the subscription is expired past grace or revoked.
    /// An empty scan while `expiresAt` is still in the future is treated as revocation.
    /// A scan that has not finished, or a network failure, never calls this.
    func handleStoreKitNoActiveEntitlement(revoked: Bool = false) {
        storeKitScanCompleted = true
        if revoked {
            clearVerifiedPro()
            return
        }
        if let cached = cache.load() {
            // Server/web Pro is not a StoreKit entitlement. An empty StoreKit scan
            // must not wipe that cache; `/api/subscription-status` is the source of truth.
            if !cached.storeKitVerified {
                return
            }
            // Auto-renewal lag: expiresAt just passed, still inside the offline grace window.
            if cached.isExpired(at: now()), !cached.isPastGrace(at: now()) {
                return
            }
            // expiresAt still in the future (or unknown) and StoreKit says nothing is
            // active → treat as revoked / refunded.
            clearVerifiedPro()
            return
        }
        if storeKitVerified {
            clearVerifiedPro()
        }
    }

    /// StoreKit reports no current entitlement (expired / refunded) — server status is truth again.
    func clearVerifiedPro() {
        storeKitVerified = false
        storeKitPlan = nil
        cachedProductId = nil
        cachedExpiresAt = nil
        cache.clear()
        if lastServerPro == true {
            return
        }
        status = SubscriptionStatus(
            pro: false,
            unlimited: status.unlimited,
            status: "inactive",
            plan: nil,
            email: status.email,
            asksUsedToday: status.asksUsedToday,
            asksLimit: status.asksLimit ?? SubscriptionStatus.freePeekDefault.asksLimit,
            asksRemaining: status.asksRemaining ?? SubscriptionStatus.freePeekDefault.asksRemaining,
            freeDailyLimit: status.freeDailyLimit,
            freePhoneTargetsEnabled: status.freePhoneTargetsEnabled,
            stripeConfigured: status.stripeConfigured
        )
    }

    func applyVerifiedPro(
        plan: SubscriptionPlan?,
        productId: String? = nil,
        expiresAt: Date? = nil,
        storeKitVerified verified: Bool = true
    ) {
        storeKitVerified = verified
        if let plan { storeKitPlan = plan }
        if let productId { cachedProductId = productId }
        if let expiresAt { cachedExpiresAt = expiresAt }
        showPaywall = false
        status = SubscriptionStatus(
            pro: true,
            unlimited: true,
            status: "active",
            plan: plan ?? storeKitPlan ?? status.plan,
            email: status.email,
            asksUsedToday: status.asksUsedToday,
            asksLimit: nil,
            asksRemaining: nil,
            freeDailyLimit: status.freeDailyLimit,
            freePhoneTargetsEnabled: status.freePhoneTargetsEnabled,
            stripeConfigured: status.stripeConfigured
        )
        persistCache(storeKitVerified: storeKitVerified)
    }

    /// Test / StoreKit hook: current Keychain (or injected) cache snapshot.
    func cachedEntitlement() -> CachedProEntitlement? {
        cache.load()
    }

    // MARK: - Cache

    private func hydrateFromCache() {
        guard let cached = cache.load() else { return }
        cachedProductId = cached.productId
        cachedExpiresAt = cached.expiresAt
        storeKitPlan = cached.plan
        guard cached.isActive(at: now()) else { return }
        storeKitVerified = cached.storeKitVerified
        status = SubscriptionStatus(
            pro: true,
            unlimited: true,
            status: "active",
            plan: cached.plan,
            email: nil,
            asksUsedToday: 0,
            asksLimit: nil,
            asksRemaining: nil,
            freeDailyLimit: SubscriptionStatus.freePeekDefault.freeDailyLimit,
            freePhoneTargetsEnabled: true,
            stripeConfigured: false
        )
    }

    private func cachedEntitlementIsActive() -> Bool {
        cache.load()?.isActive(at: now()) == true
    }

    private func persistCache(storeKitVerified verified: Bool) {
        let entitlement = CachedProEntitlement(
            plan: storeKitPlan ?? status.plan,
            productId: cachedProductId,
            expiresAt: cachedExpiresAt,
            lastVerifiedAt: now(),
            storeKitVerified: verified
        )
        cache.save(entitlement)
    }

    private func clearCachedPro() {
        cache.clear()
        cachedProductId = nil
        cachedExpiresAt = nil
    }
}
