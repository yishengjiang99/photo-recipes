import Foundation
import StoreKit

/// Product IDs — must match App Store Connect + Products.storekit exactly.
enum IAPProductID {
    static let monthly = "com.ragnus.mvp.pro.monthly"
    static let yearly = "com.ragnus.mvp.pro.yearly"
    static let all: Set<String> = [monthly, yearly]

    static func plan(for productId: String) -> SubscriptionPlan? {
        switch productId {
        case monthly: return .monthly
        case yearly: return .yearly
        default: return nil
        }
    }
}

@MainActor
final class StoreKitManager: ObservableObject {
    @Published private(set) var products: [Product] = []
    @Published private(set) var purchasedProductIDs: Set<String> = []
    @Published private(set) var isLoading = false
    @Published var purchaseError: String?
    @Published private(set) var isPurchasing = false

    /// Distinguishable outcome of the most recent `purchase(_:)` call
    /// (Workstream D). The legacy Bool return cannot tell a user cancel from
    /// an Ask-to-Buy pending or a verified-but-not-entitled result; this can.
    enum PurchaseOutcome: Equatable {
        case verified(transactionId: String, entitlementActivated: Bool)
        case cancelled
        case pending
        case failed(category: String)
        case unverified
    }

    @Published private(set) var lastPurchaseOutcome: PurchaseOutcome?
    /// Transaction environment of the last verified purchase ("Sandbox"/"Production").
    private(set) var lastVerifiedEnvironment: String?

    /// Result of the most recent /api/iap/verify round (server-side Pro, not just local StoreKit).
    private(set) var serverConfirmedPro = false
    private var lastSyncError: String?
    private var updatesTask: Task<Void, Never>?
    private let api: APIClient
    private let entitlements: EntitlementsStore

    init(api: APIClient = .shared, entitlements: EntitlementsStore) {
        self.api = api
        self.entitlements = entitlements
        updatesTask = Task { [weak self] in
            await self?.listenForTransactions()
        }
        api.paywallRecovery = { [weak self] in
            await self?.recoverFromServerPaywall() ?? .notEntitled
        }
    }

    /// Server said 402 — re-verify current App Store entitlements so a subscriber isn't gated as Free Peek.
    func recoverFromServerPaywall() async -> APIClient.PaywallRecovery {
        serverConfirmedPro = false
        lastSyncError = nil
        // 402 recovery needs the server cookie/session refreshed before retrying.
        // Timeouts are already bounded by the short entitlement session.
        await refreshEntitlementsFromCurrentEntitlements(awaitServerSync: true)
        let localPro = !purchasedProductIDs.isEmpty || entitlements.hasLocalPro
        if !localPro { return .notEntitled }
        if serverConfirmedPro { return .synced }
        // Live StoreKit / cached Keychain Pro is enough for on-device features.
        // Server-only calls should surface an honest offline / unavailable message.
        return .localPro
    }

    deinit {
        updatesTask?.cancel()
    }

    var yearlyProduct: Product? {
        products.first { $0.id == IAPProductID.yearly }
    }

    var monthlyProduct: Product? {
        products.first { $0.id == IAPProductID.monthly }
    }

    /// Loads both subscriptions. StoreKit returns an EMPTY array (no error) when products are not yet
    /// available to this storefront/sandbox, so retry with backoff and surface a message instead of
    /// leaving the paywall stuck on disabled placeholders.
    func loadProducts() async {
        if isLoading { return }
        isLoading = true
        purchaseError = nil
        defer { isLoading = false }
        let delays: [UInt64] = [0, 1, 2, 4]
        var lastError: Error?
        for delay in delays {
            if delay > 0 { try? await Task.sleep(nanoseconds: delay * 1_000_000_000) }
            if Task.isCancelled { return }
            do {
                let loaded = try await Product.products(for: IAPProductID.all)
                if !loaded.isEmpty {
                    products = loaded.sorted { lhs, rhs in
                        if lhs.id == IAPProductID.yearly { return true }
                        if rhs.id == IAPProductID.yearly { return false }
                        return lhs.price < rhs.price
                    }
                    if loaded.count < IAPProductID.all.count {
                        print("[IAP] partial products: \(loaded.map(\.id))")
                    }
                    return
                }
                lastError = nil
            } catch {
                lastError = error
            }
        }
        if let lastError {
            purchaseError = "Could not load subscriptions: \(lastError.localizedDescription). Tap Retry."
        } else {
            purchaseError = "Subscriptions are not available from the App Store right now. Tap Retry."
        }
    }

    var productsUnavailable: Bool { products.isEmpty && !isLoading }

    func purchase(_ product: Product) async -> Bool {
        isPurchasing = true
        purchaseError = nil
        lastPurchaseOutcome = nil
        defer { isPurchasing = false }
        let plan = PurchaseTelemetry.plan(for: product.id)
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction: Transaction
                do {
                    transaction = try checkVerified(verification)
                } catch {
                    Analytics.shared.track("purchase_failed", props: PurchaseTelemetry.failedProps(
                        error: error, productId: product.id, plan: plan, stage: "verification"))
                    lastPurchaseOutcome = .unverified
                    throw PurchaseTelemetry.AlreadyTracked(underlying: error)
                }
                let jws = verification.jwsRepresentation
                await syncEntitlement(
                    signedTransaction: jws,
                    productId: product.id,
                    transaction: transaction
                )
                await transaction.finish()
                lastVerifiedEnvironment = transaction.environment.rawValue
                lastPurchaseOutcome = .verified(
                    transactionId: String(transaction.id),
                    entitlementActivated: entitlements.isPro
                )
                purchasedProductIDs.insert(product.id)
                MetaEvents.logSubscriptionPurchase(
                    productId: product.id,
                    price: product.price,
                    currencyCode: product.priceFormatStyle.currencyCode,
                    isTrial: transaction.offerType == .introductory
                )
                return true
            case .userCancelled:
                Analytics.shared.track("purchase_cancelled", props: PurchaseTelemetry.baseProps(
                    productId: product.id, plan: plan))
                lastPurchaseOutcome = .cancelled
                return false
            case .pending:
                Analytics.shared.track("purchase_pending", props: PurchaseTelemetry.baseProps(
                    productId: product.id, plan: plan))
                lastPurchaseOutcome = .pending
                purchaseError = "Purchase is pending approval."
                return false
            @unknown default:
                return false
            }
        } catch let tracked as PurchaseTelemetry.AlreadyTracked {
            purchaseError = tracked.underlying.localizedDescription
            return false
        } catch {
            Analytics.shared.track("purchase_failed", props: PurchaseTelemetry.failedProps(
                error: error, productId: product.id, plan: plan, stage: "purchase"))
            if lastPurchaseOutcome == nil { lastPurchaseOutcome = .failed(category: "storekit_error") }
            purchaseError = error.localizedDescription
            return false
        }
    }

    func restore() async {
        isLoading = true
        purchaseError = nil
        defer { isLoading = false }
        do {
            try await AppStore.sync()
            await refreshEntitlementsFromCurrentEntitlements()
            await entitlements.refresh()
        } catch {
            purchaseError = "Restore failed: \(error.localizedDescription)"
        }
    }

    private func listenForTransactions() async {
        for await update in Transaction.updates {
            do {
                let transaction = try checkVerified(update)
                await syncEntitlement(
                    signedTransaction: update.jwsRepresentation,
                    productId: transaction.productID,
                    transaction: transaction
                )
                await transaction.finish()
                purchasedProductIDs.insert(transaction.productID)
                // Refunds/revocations are not purchases — don't log them to Meta.
                if transaction.revocationDate == nil {
                    logMetaRenewal(productId: transaction.productID)
                }
            } catch {
                // Ignore unverified updates
            }
        }
    }

    /// Logs subscription renewals (and other out-of-band subscription payments)
    /// to Meta. Looks up the StoreKit product for price/currency; skips silently
    /// if the product isn't loaded.
    private func logMetaRenewal(productId: String) {
        guard let product = products.first(where: { $0.id == productId }) else { return }
        MetaEvents.logSubscriptionPurchase(
            productId: productId,
            price: product.price,
            currencyCode: product.priceFormatStyle.currencyCode,
            isTrial: false
        )
    }

    func refreshEntitlementsFromCurrentEntitlements(awaitServerSync: Bool = false) async {
        var ids = Set<String>()
        var sawRevokedPro = false
        for await result in Transaction.currentEntitlements {
            do {
                let transaction = try checkVerified(result)
                guard IAPProductID.all.contains(transaction.productID) else { continue }
                if transaction.revocationDate != nil {
                    sawRevokedPro = true
                    continue
                }
                let live = transaction.expirationDate.map { $0 > Date() } ?? true
                guard live else { continue }
                ids.insert(transaction.productID)
                await syncEntitlement(
                    signedTransaction: result.jwsRepresentation,
                    productId: transaction.productID,
                    transaction: transaction,
                    awaitServerSync: awaitServerSync
                )
            } catch {
                continue
            }
        }
        purchasedProductIDs = ids
        if ids.isEmpty {
            entitlements.handleStoreKitNoActiveEntitlement(revoked: sawRevokedPro)
        } else {
            entitlements.noteStoreKitActiveEntitlement()
        }
    }

    /// Grant Pro from a verified local StoreKit transaction immediately, then
    /// sync `/api/iap/verify` in the background. Server failure never revokes local Pro.
    func syncVerifiedLocalEntitlement(
        signedTransaction: String,
        productId: String,
        expirationDate: Date?,
        revocationDate: Date?,
        awaitServerSync: Bool = false
    ) async {
        guard let plan = IAPProductID.plan(for: productId) else { return }
        if revocationDate != nil {
            entitlements.handleStoreKitNoActiveEntitlement(revoked: true)
            return
        }
        let live = expirationDate.map { $0 > Date() } ?? true
        guard live else { return }

        entitlements.applyVerifiedPro(plan: plan, productId: productId, expiresAt: expirationDate)
        purchasedProductIDs.insert(productId)

        if awaitServerSync {
            await syncServerInBackground(
                signedTransaction: signedTransaction,
                productId: productId,
                plan: plan,
                expirationDate: expirationDate
            )
        } else {
            Task { [weak self] in
                await self?.syncServerInBackground(
                    signedTransaction: signedTransaction,
                    productId: productId,
                    plan: plan,
                    expirationDate: expirationDate
                )
            }
        }
    }

    private func syncEntitlement(
        signedTransaction: String,
        productId: String,
        transaction: Transaction,
        awaitServerSync: Bool = false
    ) async {
        await syncVerifiedLocalEntitlement(
            signedTransaction: signedTransaction,
            productId: productId,
            expirationDate: transaction.expirationDate,
            revocationDate: transaction.revocationDate,
            awaitServerSync: awaitServerSync
        )
    }

    private func syncServerInBackground(
        signedTransaction: String,
        productId: String,
        plan: SubscriptionPlan,
        expirationDate: Date?
    ) async {
        do {
            let res = try await api.verifyIAP(
                signedTransaction: signedTransaction,
                productId: productId,
                plan: plan
            )
            if res.pro == true {
                serverConfirmedPro = true
                entitlements.applyVerifiedPro(plan: plan, productId: productId, expiresAt: expirationDate)
            }
            await entitlements.refresh()
        } catch {
            lastSyncError = error.localizedDescription
            print("[IAP] server verify failed: \(error.localizedDescription)")
            // Keep local Pro; retry server on next launch / restore.
        }
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified(_, let error):
            throw error
        case .verified(let safe):
            return safe
        }
    }
}
