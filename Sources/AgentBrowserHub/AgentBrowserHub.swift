import AgentBrowserProtocol
import Foundation

/// A reference hub: browsers connect to it (through any transport) and it
/// relays calls to them, keeps each one's console and network log, and
/// queues review requests until a browser can show them.
///
///     let hub = AgentBrowserHub()
///     // for each accepted connection:
///     Task { await hub.serve(transport) }
///     // from an agent-facing API:
///     let page = try await hub.call(method: "navigate", params: ["url": .string("https://example.test/")])
public actor AgentBrowserHub {
    /// One connected browser.
    public struct Browser: Codable, Sendable, Identifiable {
        public let id: String
        public var identity: BrowserIdentity
        public var url: String = ""
        public var title: String = ""
        public var loading = false
        public let connectedAt: Date
        public var lastCommand: Date?
    }

    public struct ConsoleMessage: Codable, Sendable {
        public let time: Date
        public let level: String
        public let text: String
    }

    /// A review request and what became of it.
    public struct Review: Codable, Sendable, Identifiable {
        public enum State: String, Codable, Sendable { case queued, delivered, expired, failed }
        public let id: String
        public let url: String
        public let note: String
        /// The browser it's for, by name; empty means any.
        public var target: String
        public var state: State
        public let requestedAt: Date
        public var expiresAt: Date?
        public var deliveredTo: String?
        public var error: String?
    }

    public enum HubError: LocalizedError, Sendable {
        case noBrowser, onlyHeadless, headlessReview(String), unknownBrowser(String), disconnected(String)
        case timedOut(String, String), browser(String)
        public var errorDescription: String? {
            switch self {
            case .noBrowser: return "No browser is connected."
            case .onlyHeadless: return "Only headless browsers are connected; name one."
            case .headlessReview(let b): return "\(b) is headless, so nobody would see a review there."
            case .unknownBrowser(let b): return "No browser \(b) is connected."
            case .disconnected(let b): return "\(b) disconnected."
            case .timedOut(let b, let m): return "\(b) didn't answer \(m) in time."
            case .browser(let message): return message
            }
        }
    }

    /// How long a queued review waits for a browser.
    public var reviewTTL: TimeInterval = 3600
    public var maxConsole = 500
    public var maxNetwork = 500
    /// Called after browsers connect, disconnect or change page.
    public var onChange: (@Sendable () -> Void)?

    private struct Connection {
        var info: Browser
        let transport: any AgentBrowserTransport
        var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
        var console: [ConsoleMessage] = []
        var network: [NetworkRequest] = []
    }

    private var connections: [String: Connection] = [:]
    private var order: [String] = []
    private var reviews: [Review] = []
    private var nextCall = 0

    public init() {}

    public func setOnChange(_ f: (@Sendable () -> Void)?) { onChange = f }

    // MARK: Connections

    /// Runs one browser's connection until it ends.
    public func serve(_ transport: any AgentBrowserTransport) async {
        guard let first = try? await transport.receive(), let hello = try? FrameCoder.decode(first),
              let identity = hello.identity else {
            await transport.close()
            return
        }
        let id = "br-" + UUID().uuidString.prefix(12).lowercased()
        connections[id] = Connection(info: Browser(id: id, identity: identity, connectedAt: Date()), transport: transport)
        order.append(id)
        try? await transport.send(FrameCoder.encode(.welcome(id: id)))
        onChange?()
        Task { await self.deliverQueued(to: id) }

        while let text = try? await transport.receive(), let frame = try? FrameCoder.decode(text) {
            receive(frame, from: id)
        }
        disconnect(id)
    }

    private func receive(_ f: Frame, from id: String) {
        guard var c = connections[id] else { return }
        switch f.type {
        case "result":
            if case .int(let n)? = f.id, let waiter = c.pending.removeValue(forKey: n) {
                connections[id] = c
                if let error = f.error { waiter.resume(throwing: HubError.browser(error)) }
                else { waiter.resume(returning: f.result ?? .object([:])) }
                return
            }
        case "page":
            c.info.url = f.url ?? ""; c.info.title = f.title ?? ""; c.info.loading = f.loading ?? false
            connections[id] = c
            onChange?()
            return
        case "viewport":
            c.info.identity.viewport = Viewport(width: f.width ?? 0, height: f.height ?? 0)
        case "console":
            c.console.append(ConsoleMessage(time: Date(), level: f.level ?? "log", text: f.text ?? ""))
            if c.console.count > maxConsole { c.console.removeFirst(c.console.count - maxConsole) }
        case "network":
            guard let r = f.request else { return }
            if let i = c.network.lastIndex(where: { $0.id == r.id }) { c.network[i] = r } else {
                c.network.append(r)
                if c.network.count > maxNetwork { c.network.removeFirst(c.network.count - maxNetwork) }
            }
        default:
            return
        }
        connections[id] = c
    }

    private func disconnect(_ id: String) {
        guard let c = connections.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }
        for waiter in c.pending.values { waiter.resume(throwing: HubError.disconnected(c.info.identity.name)) }
        onChange?()
    }

    /// The connected browsers, newest first.
    public func browsers() -> [Browser] {
        order.reversed().compactMap { connections[$0]?.info }
    }

    private func pick(_ target: String?) throws -> String {
        if let target, !target.isEmpty {
            if connections[target] != nil { return target }
            if let id = order.last(where: { connections[$0]?.info.identity.name == target }) { return id }
            throw HubError.unknownBrowser(target)
        }
        // The newest one someone can see: a headless browser is used only by
        // name, so one agent's doesn't become every agent's default.
        if let id = order.last(where: { connections[$0]?.info.identity.headless == false }) { return id }
        throw order.isEmpty ? HubError.noBrowser : HubError.onlyHeadless
    }

    // MARK: Calls

    /// Calls a method on a browser (by id or name; nil for the newest) and
    /// waits for its answer.
    public func call(browser: String? = nil, method: String, params: [String: JSONValue] = [:],
                     timeout: Duration = .seconds(30)) async throws -> JSONValue {
        let id = try pick(browser)
        nextCall += 1
        let n = nextCall
        connections[id]?.info.lastCommand = Date()
        guard let transport = connections[id]?.transport, let name = connections[id]?.info.identity.name else {
            throw HubError.noBrowser
        }
        let frame = try FrameCoder.encode(.call(id: n, method: method, params: .object(params)))
        Task {
            try? await Task.sleep(for: timeout)
            self.expireCall(id, n, method)
        }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSONValue, Error>) in
            connections[id]?.pending[n] = c
            Task {
                do { try await transport.send(frame) } catch { self.failCall(id, n, HubError.disconnected(name)) }
            }
        }
    }

    private func expireCall(_ id: String, _ n: Int, _ method: String) {
        guard let waiter = connections[id]?.pending.removeValue(forKey: n) else { return }
        waiter.resume(throwing: HubError.timedOut(connections[id]?.info.identity.name ?? id, method))
    }

    private func failCall(_ id: String, _ n: Int, _ error: Error) {
        connections[id]?.pending.removeValue(forKey: n)?.resume(throwing: error)
    }

    public func console(browser: String? = nil, clear: Bool = true) throws -> [ConsoleMessage] {
        let id = try pick(browser)
        let out = connections[id]?.console ?? []
        if clear { connections[id]?.console = [] }
        return out
    }

    public func network(browser: String? = nil, clear: Bool = false) throws -> [NetworkRequest] {
        let id = try pick(browser)
        let out = (connections[id]?.network ?? []).map(\.summary)
        if clear { connections[id]?.network = [] }
        return out
    }

    public func networkRequest(browser: String? = nil, id requestID: String) throws -> NetworkRequest? {
        let id = try pick(browser)
        return connections[id]?.network.last { $0.id == requestID }
    }

    // MARK: Reviews

    /// Shows a page to the user with a note, now if the browser (or any, with
    /// nil) is connected, else queued until one is, for up to reviewTTL.
    public func requestReview(browser: String? = nil, url: String, note: String) async throws -> Review {
        expireReviews()
        if let b = browser, let id = try? pick(b), let info = connections[id]?.info, info.identity.headless {
            throw HubError.headlessReview(info.identity.name)
        }
        var r = Review(id: "rv-" + UUID().uuidString.prefix(10).lowercased(), url: url, note: note,
                       target: browser ?? "", state: .queued, requestedAt: Date())
        if let id = try? pick(browser) {
            r.target = connections[id]?.info.identity.name ?? r.target
            reviews.append(r)
            return await deliver(r.id, to: id)
        }
        if let b = browser, let name = connections[b]?.info.identity.name { r.target = name }
        r.expiresAt = r.requestedAt.addingTimeInterval(reviewTTL)
        reviews.append(r)
        return r
    }

    /// Review requests, newest first.
    public func reviewList(id: String? = nil) -> [Review] {
        expireReviews()
        return reviews.filter { id == nil || $0.id == id }.sorted { $0.requestedAt > $1.requestedAt }
    }

    private func deliverQueued(to id: String) async {
        guard let info = connections[id]?.info, !info.identity.headless else { return }
        let name = info.identity.name
        for r in reviews where r.state == .queued && (r.target.isEmpty || r.target == name) {
            _ = await deliver(r.id, to: id)
        }
    }

    private func deliver(_ reviewID: String, to id: String) async -> Review {
        guard let r = reviews.first(where: { $0.id == reviewID }) else { fatalError("unknown review") }
        let name = connections[id]?.info.identity.name
        do {
            _ = try await call(browser: id, method: "review", params: ["url": .string(r.url), "note": .string(r.note)],
                               timeout: .seconds(15))
            update(reviewID) { $0.state = .delivered; $0.deliveredTo = name; $0.expiresAt = nil }
        } catch HubError.disconnected {
            update(reviewID) { $0.state = .queued; $0.expiresAt = $0.expiresAt ?? $0.requestedAt.addingTimeInterval(self.reviewTTL) }
        } catch {
            update(reviewID) { $0.state = .failed; $0.error = error.localizedDescription }
        }
        return reviews.first { $0.id == reviewID }!
    }

    private func update(_ id: String, _ change: (inout Review) -> Void) {
        if let i = reviews.firstIndex(where: { $0.id == id }) { change(&reviews[i]) }
    }

    private func expireReviews(now: Date = Date()) {
        for i in reviews.indices where reviews[i].state == .queued && (reviews[i].expiresAt ?? .distantFuture) < now {
            reviews[i].state = .expired
            reviews[i].error = "No browser was available in time, so the user never saw it."
        }
        reviews.removeAll { $0.state != .queued && now.timeIntervalSince($0.requestedAt) > 86_400 }
    }

    /// For tests: expire as if `now` were later.
    public func expireReviews(asOf now: Date) { expireReviews(now: now) }
}
