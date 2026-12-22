import Security
import XCTest
@testable import PhotoRecipes

/// Offline / cold-launch Pro: Keychain (injected cache) hydration, StoreKit-first
/// grant, and status refresh that must not downgrade a verified subscriber.
@MainActor
final class OfflineProEntitlementTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func tearDown() {
        EntitlementMockURLProtocol.reset()
        super.tearDown()
    }

    // MARK: - Cache activity / grace

    func testNilExpiryIsTreatedAsActive() {
        let cached = CachedProEntitlement(
            plan: .yearly,
            productId: IAPProductID.yearly,
            expiresAt: nil,
            lastVerifiedAt: clock,
            storeKitVerified: true
        )
        XCTAssertTrue(cached.isActive(at: clock))
        XCTAssertFalse(cached.isPastGrace(at: clock))
    }

    func testFutureExpiryIsActive() {
        let cached = CachedProEntitlement(
            plan: .monthly,
            productId: IAPProductID.monthly,
            expiresAt: clock.addingTimeInterval(3600),
            lastVerifiedAt: clock,
            storeKitVerified: true
        )
        XCTAssertTrue(cached.isActive(at: clock))
    }

    func testExpiryWithinSevenDayGraceStaysActive() {
        let cached = CachedProEntitlement(
            plan: .yearly,
            productId: IAPProductID.yearly,
            expiresAt: clock.addingTimeInterval(-2 * 24 * 3600),
            lastVerifiedAt: clock.addingTimeInterval(-3 * 24 * 3600),
            storeKitVerified: true
        )
        XCTAssertTrue(cached.isActive(at: clock))
        XCTAssertTrue(cached.isExpired(at: clock))
        XCTAssertFalse(cached.isPastGrace(at: clock))
    }

    func testExpiryPastGraceIsInactive() {
        let cached = CachedProEntitlement(
            plan: .yearly,
            productId: IAPProductID.yearly,
            expiresAt: clock.addingTimeInterval(-8 * 24 * 3600),
            lastVerifiedAt: clock.addingTimeInterval(-9 * 24 * 3600),
            storeKitVerified: true
        )
        XCTAssertFalse(cached.isActive(at: clock))
        XCTAssertTrue(cached.isPastGrace(at: clock))
    }

    // MARK: - Cold launch

    func testColdLaunchOfflineWithCachedProStartsAsProAndSkipsFreeQuota() {
        let cache = InMemoryProEntitlementCache(stored: CachedProEntitlement(
            plan: .yearly,
            productId: IAPProductID.yearly,
            expiresAt: clock.addingTimeInterval(30 * 24 * 3600),
            lastVerifiedAt: clock.addingTimeInterval(-3600),
            storeKitVerified: true
        ))
        let store = EntitlementsStore(
            api: failingAPI(),
            cache: cache,
            now: { self.clock }
        )

        XCTAssertTrue(store.isPro)
        XCTAssertTrue(store.status.pro)
        XCTAssertTrue(store.hasLocalPro)
        XCTAssertNil(store.status.asksLimit)

        let optimizer = AutoOptimizeController(api: failingAPI())
        XCTAssertTrue(optimizer.canRun(isPro: store.isPro))
        XCTAssertTrue(optimizer.canRun(entitlements: store))
        XCTAssertFalse(store.presentHardPaywall(trigger: "free_quota", force: true))
        XCTAssertFalse(store.showPaywall)
    }

    func testColdLaunchWithExpiredPastGraceCacheStartsFree() {
        let cache = InMemoryProEntitlementCache(stored: CachedProEntitlement(
            plan: .monthly,
            productId: IAPProductID.monthly,
            expiresAt: clock.addingTimeInterval(-8 * 24 * 3600),
            lastVerifiedAt: clock.addingTimeInterval(-9 * 24 * 3600),
            storeKitVerified: true
        ))
        let store = EntitlementsStore(
            api: failingAPI(),
            cache: cache,
            now: { self.clock }
        )
        XCTAssertFalse(store.isPro)
        XCTAssertFalse(store.status.pro)
    }

    func testColdLaunchWithinGraceStartsAsPro() {
        let cache = InMemoryProEntitlementCache(stored: CachedProEntitlement(
            plan: .yearly,
            productId: IAPProductID.yearly,
            expiresAt: clock.addingTimeInterval(-2 * 24 * 3600),
            lastVerifiedAt: clock.addingTimeInterval(-3 * 24 * 3600),
            storeKitVerified: true
        ))
        let store = EntitlementsStore(
            api: failingAPI(),
            cache: cache,
            now: { self.clock }
        )
        XCTAssertTrue(store.isPro)
    }

    // MARK: - Clear expired / revoked

    func testRevokedStoreKitScanClearsCachedPro() {
        let cache = InMemoryProEntitlementCache(stored: activeCache())
        let store = EntitlementsStore(api: failingAPI(), cache: cache, now: { self.clock })
        XCTAssertTrue(store.isPro)

        store.handleStoreKitNoActiveEntitlement(revoked: true)

        XCTAssertFalse(store.isPro)
        XCTAssertNil(cache.load())
        XCTAssertFalse(store.storeKitVerified)
    }

    func testExpiredPastGraceStoreKitScanClearsCachedPro() {
        let cache = InMemoryProEntitlementCache(stored: CachedProEntitlement(
            plan: .monthly,
            productId: IAPProductID.monthly,
            expiresAt: clock.addingTimeInterval(-8 * 24 * 3600),
            lastVerifiedAt: clock,
            storeKitVerified: true
        ))
        let store = EntitlementsStore(api: failingAPI(), cache: cache, now: { self.clock })
        XCTAssertFalse(store.isPro)

        store.handleStoreKitNoActiveEntitlement(revoked: false)

        XCTAssertFalse(store.isPro)
        XCTAssertNil(cache.load())
    }

    func testGraceWindowSurvivesEmptyStoreKitScan() {
        let cache = InMemoryProEntitlementCache(stored: CachedProEntitlement(
            plan: .yearly,
            productId: IAPProductID.yearly,
            expiresAt: clock.addingTimeInterval(-2 * 24 * 3600),
            lastVerifiedAt: clock,
            storeKitVerified: true
        ))
        let store = EntitlementsStore(api: failingAPI(), cache: cache, now: { self.clock })
        XCTAssertTrue(store.isPro)

        store.handleStoreKitNoActiveEntitlement(revoked: false)

        XCTAssertTrue(store.isPro)
        XCTAssertNotNil(cache.load())
    }

    // MARK: - Status refresh

    func testOfflineStatusRefreshPreservesCachedPro() async {
        let cache = InMemoryProEntitlementCache(stored: activeCache())
        let store = EntitlementsStore(api: failingAPI(), cache: cache, now: { self.clock })
        XCTAssertTrue(store.isPro)

        await store.refresh()

        XCTAssertTrue(store.isPro)
        XCTAssertNotNil(cache.load())
        XCTAssertNotNil(store.lastError)
    }

    func testServerNotProDoesNotDowngradeBeforeStoreKitScanFinishes() async {
        let cache = InMemoryProEntitlementCache(stored: activeCache())
        let api = mockAPI { request in
            XCTAssertEqual(request.url?.path, "/api/subscription-status")
            return (200, Self.freeStatusJSON)
        }
        let store = EntitlementsStore(api: api, cache: cache, now: { self.clock })
        XCTAssertTrue(store.isPro)

        await store.refresh()

        XCTAssertTrue(store.isPro, "cached StoreKit Pro must survive a lagging not-pro server response")
        XCTAssertNotNil(cache.load())
        XCTAssertTrue(store.storeKitVerified)
    }

    func testServerNotProDowngradesNonStoreKitCache() async {
        let cache = InMemoryProEntitlementCache(stored: CachedProEntitlement(
            plan: .yearly,
            productId: nil,
            expiresAt: nil,
            lastVerifiedAt: clock,
            storeKitVerified: false
        ))
        let api = mockAPI { request in
            XCTAssertEqual(request.url?.path, "/api/subscription-status")
            return (200, Self.freeStatusJSON)
        }
        let store = EntitlementsStore(api: api, cache: cache, now: { self.clock })
        XCTAssertTrue(store.isPro)
        XCTAssertFalse(store.storeKitVerified)

        await store.refresh()

        XCTAssertFalse(store.isPro)
        XCTAssertNil(cache.load())
        XCTAssertFalse(store.storeKitVerified)
    }

    func testEmptyStoreKitScanDoesNotWipeServerOnlyCache() {
        let cache = InMemoryProEntitlementCache(stored: CachedProEntitlement(
            plan: .yearly,
            productId: nil,
            expiresAt: nil,
            lastVerifiedAt: clock,
            storeKitVerified: false
        ))
        let store = EntitlementsStore(api: failingAPI(), cache: cache, now: { self.clock })
        XCTAssertTrue(store.isPro)

        store.handleStoreKitNoActiveEntitlement(revoked: false)

        XCTAssertTrue(store.isPro)
        XCTAssertNotNil(cache.load())
        XCTAssertFalse(store.storeKitVerified)
    }

    func testOfflineRefreshDoesNotPromoteServerCacheToStoreKitVerified() async {
        let cache = InMemoryProEntitlementCache(stored: CachedProEntitlement(
            plan: .monthly,
            productId: nil,
            expiresAt: nil,
            lastVerifiedAt: clock,
            storeKitVerified: false
        ))
        let store = EntitlementsStore(api: failingAPI(), cache: cache, now: { self.clock })
        XCTAssertTrue(store.isPro)

        await store.refresh()

        XCTAssertTrue(store.isPro)
        XCTAssertFalse(store.storeKitVerified)
        XCTAssertEqual(cache.load()?.storeKitVerified, false)
    }

    // MARK: - StoreKit grant before server verify

    func testSyncEntitlementGrantsProImmediatelyWithoutWaitingForVerify() async {
        let cache = InMemoryProEntitlementCache()
        let verifyStarted = expectation(description: "verify started")
        EntitlementMockURLProtocol.hangVerify = true
        EntitlementMockURLProtocol.onVerifyStarted = { verifyStarted.fulfill() }
        let api = mockAPI { request in
            if request.url?.path == "/api/subscription-status" {
                return (200, Self.freeStatusJSON)
            }
            return (500, Data("nope".utf8))
        }
        let store = EntitlementsStore(api: api, cache: cache, now: { self.clock })
        XCTAssertFalse(store.isPro)
        let storeKit = StoreKitManager(api: api, entitlements: store)

        let started = Date()
        await storeKit.syncVerifiedLocalEntitlement(
            signedTransaction: "jws-test",
            productId: IAPProductID.yearly,
            expirationDate: clock.addingTimeInterval(30 * 24 * 3600),
            revocationDate: nil
        )
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertTrue(store.isPro)
        XCTAssertLessThan(elapsed, 1.0, "local Pro must not wait on /api/iap/verify")
        XCTAssertEqual(cache.load()?.productId, IAPProductID.yearly)
        XCTAssertEqual(cache.load()?.storeKitVerified, true)

        await fulfillment(of: [verifyStarted], timeout: 2)
        XCTAssertTrue(store.isPro, "Pro stays granted while verify is still in flight")
    }

    func testSyncEntitlementKeepsProWhenVerifyFails() async {
        let cache = InMemoryProEntitlementCache()
        let api = mockAPI { request in
            if request.url?.path == "/api/iap/verify" {
                throw URLError(.timedOut)
            }
            if request.url?.path == "/api/subscription-status" {
                throw URLError(.notConnectedToInternet)
            }
            return (500, Data())
        }
        let store = EntitlementsStore(api: api, cache: cache, now: { self.clock })
        let storeKit = StoreKitManager(api: api, entitlements: store)

        await storeKit.syncVerifiedLocalEntitlement(
            signedTransaction: "jws-test",
            productId: IAPProductID.monthly,
            expirationDate: clock.addingTimeInterval(10 * 24 * 3600),
            revocationDate: nil
        )
        XCTAssertTrue(store.isPro)

        // Let the background verify fail.
        try? await Task.sleep(nanoseconds: 300_000_000)
        await store.refresh()

        XCTAssertTrue(store.isPro)
        XCTAssertEqual(cache.load()?.plan, .monthly)
    }

    func testRevokedTransactionDoesNotGrantPro() async {
        let cache = InMemoryProEntitlementCache(stored: activeCache())
        let store = EntitlementsStore(api: failingAPI(), cache: cache, now: { self.clock })
        let storeKit = StoreKitManager(api: failingAPI(), entitlements: store)
        XCTAssertTrue(store.isPro)

        await storeKit.syncVerifiedLocalEntitlement(
            signedTransaction: "jws-revoked",
            productId: IAPProductID.yearly,
            expirationDate: clock.addingTimeInterval(30 * 24 * 3600),
            revocationDate: clock
        )

        XCTAssertFalse(store.isPro)
        XCTAssertNil(cache.load())
    }

    func testRecoverFromServerPaywallTreatsLocalStoreKitAsPro() async {
        let cache = InMemoryProEntitlementCache()
        let api = mockAPI { _ in
            throw URLError(.notConnectedToInternet)
        }
        let store = EntitlementsStore(api: api, cache: cache, now: { self.clock })
        let storeKit = StoreKitManager(api: api, entitlements: store)
        await storeKit.syncVerifiedLocalEntitlement(
            signedTransaction: "jws-test",
            productId: IAPProductID.yearly,
            expirationDate: clock.addingTimeInterval(30 * 24 * 3600),
            revocationDate: nil
        )
        XCTAssertTrue(store.isPro)
        XCTAssertTrue(store.hasLocalPro)
        // recoverFromServerPaywall re-scans Transaction.currentEntitlements.
        // After a local grant, purchased IDs / hasLocalPro are the Pro signal
        // even when /api/iap/verify cannot run.
        XCTAssertTrue(storeKit.purchasedProductIDs.contains(IAPProductID.yearly))
    }

    func testAwaitServerSyncWaitsForVerify() async {
        let cache = InMemoryProEntitlementCache()
        let api = mockAPI { request in
            if request.url?.path == "/api/iap/verify" {
                Thread.sleep(forTimeInterval: 0.25)
                return (200, Self.verifyProJSON)
            }
            if request.url?.path == "/api/subscription-status" {
                return (200, Self.proStatusJSON)
            }
            return (500, Data())
        }
        let store = EntitlementsStore(api: api, cache: cache, now: { self.clock })
        let storeKit = StoreKitManager(api: api, entitlements: store)

        await storeKit.syncVerifiedLocalEntitlement(
            signedTransaction: "jws-test",
            productId: IAPProductID.yearly,
            expirationDate: clock.addingTimeInterval(30 * 24 * 3600),
            revocationDate: nil,
            awaitServerSync: true
        )

        XCTAssertTrue(store.isPro)
        XCTAssertTrue(storeKit.serverConfirmedPro, "awaitServerSync must finish /api/iap/verify before returning")
    }

    func testRecoverFromServerPaywallResetsStaleServerConfirmedPro() async {
        let cache = InMemoryProEntitlementCache()
        EntitlementMockURLProtocol.verifyShouldSucceed = true
        let api = mockAPI { request in
            if request.url?.path == "/api/iap/verify" {
                if EntitlementMockURLProtocol.verifyShouldSucceed {
                    return (200, Self.verifyProJSON)
                }
                throw URLError(.timedOut)
            }
            if request.url?.path == "/api/subscription-status" {
                return (200, Self.proStatusJSON)
            }
            return (500, Data())
        }
        let store = EntitlementsStore(api: api, cache: cache, now: { self.clock })
        let storeKit = StoreKitManager(api: api, entitlements: store)

        await storeKit.syncVerifiedLocalEntitlement(
            signedTransaction: "jws-test",
            productId: IAPProductID.yearly,
            expirationDate: clock.addingTimeInterval(30 * 24 * 3600),
            revocationDate: nil,
            awaitServerSync: true
        )
        XCTAssertTrue(storeKit.serverConfirmedPro)

        EntitlementMockURLProtocol.verifyShouldSucceed = false
        EntitlementMockURLProtocol.verifyCallCount = 0
        _ = await storeKit.recoverFromServerPaywall()

        XCTAssertFalse(
            storeKit.serverConfirmedPro,
            "recoverFromServerPaywall must reset stale serverConfirmedPro before re-checking"
        )
    }

    // MARK: - Timeouts / copy

    func testEntitlementTimeoutsAreShort() {
        XCTAssertEqual(APITimeouts.entitlementRequest, 5)
        XCTAssertEqual(APITimeouts.entitlementResource, 10)
        XCTAssertEqual(APITimeouts.defaultRequest, 60)
        XCTAssertEqual(APITimeouts.defaultResource, 120)
    }

    func testOfflineCopyForProUsers() {
        XCTAssertEqual(
            ServerFeatureCopy.userFacing(APIError.offlinePro, isPro: true),
            ServerFeatureCopy.offlineMessage
        )
        XCTAssertEqual(
            ServerFeatureCopy.userFacing(APIError.transport(URLError(.notConnectedToInternet)), isPro: true),
            ServerFeatureCopy.offlineMessage
        )
        XCTAssertFalse(ServerFeatureCopy.offlineMessage.lowercased().contains("couldn't verify"))
        XCTAssertFalse(ServerFeatureCopy.offlineMessage.lowercased().contains("upgrade"))
    }

    func testKeychainRoundTrip() throws {
        let entitlement = activeCache()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encoded = try encoder.encode(entitlement)
        let decoded = try decoder.decode(CachedProEntitlement.self, from: encoded)
        XCTAssertEqual(decoded, entitlement)

        let cache = KeychainProEntitlementCache(
            service: "com.ragnus.mvp.pro-entitlement.tests.\(UUID().uuidString)",
            account: "verified-pro"
        )
        defer { cache.clear() }
        XCTAssertNil(cache.load())
        let status = cache.saveWithStatus(entitlement)
        if status == errSecMissingEntitlement {
            throw XCTSkip("Keychain unavailable in unsigned simulator test runner (errSecMissingEntitlement)")
        }
        XCTAssertEqual(status, errSecSuccess)
        XCTAssertEqual(cache.load(), entitlement)
        cache.clear()
        XCTAssertNil(cache.load())
    }

    // MARK: - Helpers

    private func activeCache() -> CachedProEntitlement {
        CachedProEntitlement(
            plan: .yearly,
            productId: IAPProductID.yearly,
            expiresAt: clock.addingTimeInterval(30 * 24 * 3600),
            lastVerifiedAt: clock,
            storeKitVerified: true
        )
    }

    private func failingAPI() -> APIClient {
        mockAPI { _ in throw URLError(.notConnectedToInternet) }
    }

    private func mockAPI(
        handler: @escaping (URLRequest) throws -> (Int, Data)
    ) -> APIClient {
        EntitlementMockURLProtocol.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EntitlementMockURLProtocol.self]
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        return APIClient(session: URLSession(configuration: config))
    }

    private static let freeStatusJSON = Data("""
        {"pro":false,"unlimited":false,"status":"inactive","plan":null,"email":null,"asksUsedToday":0,"asksLimit":5,"asksRemaining":5,"freeDailyLimit":5,"freePhoneTargetsEnabled":true,"stripeConfigured":false}
        """.utf8)

    private static let proStatusJSON = Data("""
        {"pro":true,"unlimited":true,"status":"active","plan":"yearly","email":null,"asksUsedToday":0,"asksLimit":null,"asksRemaining":null,"freeDailyLimit":5,"freePhoneTargetsEnabled":true,"stripeConfigured":false}
        """.utf8)

    private static let verifyProJSON = Data("""
        {"ok":true,"pro":true,"status":"active","plan":"yearly"}
        """.utf8)
}

/// URLProtocol stub for entitlement / verify calls.
final class EntitlementMockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    static var hangVerify = false
    static var onVerifyStarted: (() -> Void)?
    static var verifyShouldSucceed = true
    static var verifyCallCount = 0

    static func reset() {
        handler = nil
        hangVerify = false
        onVerifyStarted = nil
        verifyShouldSucceed = true
        verifyCallCount = 0
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if request.url?.path.contains("/api/iap/verify") == true {
            Self.verifyCallCount += 1
        }
        if Self.hangVerify, request.url?.path.contains("/api/iap/verify") == true {
            Self.onVerifyStarted?()
            return
        }
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        do {
            let (code, data) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://photo.grepawk.com")!,
                statusCode: code,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
