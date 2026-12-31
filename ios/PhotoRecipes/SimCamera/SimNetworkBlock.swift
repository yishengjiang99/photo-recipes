#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Fails every request the app process makes, before anything is sent, and records the host.
/// Covers URLSession (shared, default, ephemeral, background, with or without a delegate) and NSURLConnection,
/// so SDKs are blocked too. Not covered: requests made by iOS itself for the app, such as StoreKit.
final class SimNetworkBlock: URLProtocol {
    private static let lock = NSLock()
    private static var hosts: [String: Int] = [:]
    private(set) static var installed = false
    static var blocked: [String: Int] { lock.withLock { hosts } }

    static func install() {
        guard !installed else { return }
        installed = true
        URLProtocol.registerClass(SimNetworkBlock.self)
        let meta: AnyClass = object_getClass(URLSession.self)!
        typealias Make = @convention(c) (AnyObject, Selector, URLSessionConfiguration) -> URLSession
        typealias MakeFull = @convention(c) (AnyObject, Selector, URLSessionConfiguration, AnyObject?, OperationQueue?) -> URLSession
        simReplace(meta, NSSelectorFromString("sessionWithConfiguration:")) { original in
            let call = unsafeBitCast(original.imp, to: Make.self)
            return { (target: AnyObject, config: URLSessionConfiguration) in call(target, original.selector, closed(config)) } as @convention(block) (AnyObject, URLSessionConfiguration) -> URLSession
        }
        simReplace(meta, NSSelectorFromString("sessionWithConfiguration:delegate:delegateQueue:")) { original in
            let call = unsafeBitCast(original.imp, to: MakeFull.self)
            return { (target: AnyObject, config: URLSessionConfiguration, delegate: AnyObject?, queue: OperationQueue?) in
                call(target, original.selector, closed(config), delegate, queue)
            } as @convention(block) (AnyObject, URLSessionConfiguration, AnyObject?, OperationQueue?) -> URLSession
        }
    }

    /// Background sessions run in another process, out of reach, so they become ordinary blocked ones.
    private static func closed(_ config: URLSessionConfiguration) -> URLSessionConfiguration {
        let copy = config.identifier == nil ? (config.copy() as! URLSessionConfiguration) : URLSessionConfiguration.ephemeral
        copy.protocolClasses = [SimNetworkBlock.self]
        return copy
    }

    override class func canInit(with request: URLRequest) -> Bool { !(request.url?.isFileURL ?? false) }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.hosts[request.url?.host ?? "unknown", default: 0] += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}

    /// Tries each kind of request against `url`. Returns the names of any that got an answer.
    static func leaks(to url: URL) async -> [String] {
        let sessions: [(String, URLSession)] = [
            ("shared", .shared), ("default", URLSession(configuration: .default)), ("ephemeral", URLSession(configuration: .ephemeral)),
            ("delegate", URLSession(configuration: .default, delegate: nil, delegateQueue: nil)),
            ("background", URLSession(configuration: .background(withIdentifier: "sim-camera.leak-check"))),
        ]
        var open: [String] = []
        for (name, session) in sessions {
            if (try? await session.data(from: url)) != nil { open.append("\(name) data") }
            if (try? await session.upload(for: { var r = URLRequest(url: url); r.httpMethod = "POST"; return r }(), from: Data([1]))) != nil { open.append("\(name) upload") }
            if (try? await session.download(from: url)) != nil { open.append("\(name) download") }
        }
        if await Task.detached(operation: { try? Data(contentsOf: url) }).value != nil { open.append("Data(contentsOf:)") }
        return open
    }
}

/// Replace a method, giving the new block the original implementation.
func simReplace(_ cls: AnyClass, _ selector: Selector, _ make: ((imp: IMP, selector: Selector)) -> Any) {
    guard let method = class_getInstanceMethod(cls, selector) else { fatalError("Simulated camera: \(selector) is missing in this iOS version") }
    method_setImplementation(method, imp_implementationWithBlock(make((method_getImplementation(method), selector))))
}
#endif
