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

        /// As listed to viewers.
        public var summary: BrowserSummary {
            BrowserSummary(id: id, identity: identity, url: url, title: title, loading: loading)
        }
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
        case timedOut(String, String), browser(String), viewerNeedsBrowser, agentOnly(String)
        public var errorDescription: String? {
            switch self {
            case .noBrowser: return "No browser is connected."
            case .onlyHeadless: return "Only headless browsers are connected; name one."
            case .headlessReview(let b): return "\(b) is headless, so nobody would see a review there."
            case .unknownBrowser(let b): return "No browser \(b) is connected."
            case .disconnected(let b): return "\(b) disconnected."
            case .timedOut(let b, let m): return "\(b) didn't answer \(m) in time."
            case .browser(let message): return message
            case .viewerNeedsBrowser: return "Name the browser; viewers have no default."
            case .agentOnly(let m): return "Viewers can't call \(m); it stays with the agent."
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
        /// The screencast the hub is running on this browser, if any.
        var screencast: ScreencastOptions?
        /// Screencast frames not yet acknowledged to the browser.
        var unacked: Set<Int> = []
        /// A tab the page opened since the agent's last result.
        var tabOpened: TabOpened?
    }

    private struct Viewer {
        let outbox: ViewerOutbox
        /// Browser id → the screencast this viewer asked for (nil: events only).
        var subscriptions: [String: ScreencastOptions?] = [:]
    }

    /// How often a page change may refresh viewers' browser lists.
    public var browserListInterval: Duration = .seconds(1)

    private var connections: [String: Connection] = [:]
    private var viewers: [UUID: Viewer] = [:]
    private var lastBrowserPush: ContinuousClock.Instant?
    private var browserPushScheduled = false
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
        pushBrowsers()
        Task { await self.deliverQueued(to: id) }

        while let text = try? await transport.receive(), let frame = try? FrameCoder.decode(text) {
            receive(frame, from: id)
        }
        disconnect(id)
    }

    private func receive(_ f: Frame, from id: String) {
        guard var c = connections[id] else { return }
        relay(f, from: id)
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
            pushBrowsers(coalesced: true)
            return
        case "screencast_frame":
            frameArrived(f, from: id)
            return
        case "tabs":
            if let opened = f.opened, opened.by == "page" { c.tabOpened = opened }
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
        for key in viewers.keys { viewers[key]?.subscriptions[id] = nil }
        onChange?()
        pushBrowsers()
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
    /// - Parameter forAgent: whether an agent made the call, so its result
    ///   should carry any tab the page opened meanwhile (viewers' calls
    ///   leave that notice for the agent).
    ///   - agent: who's calling, passed to the browser so it can show it
    ///     (PROTOCOL.md, Agents).
    public func call(browser: String? = nil, method: String, params: [String: JSONValue] = [:],
                     timeout: Duration = .seconds(30), forAgent: Bool = true,
                     agent: AgentInfo? = nil) async throws -> JSONValue {
        let id = try pick(browser)
        // A browser without tabs has one; the hub answers for it.
        if let info = connections[id]?.info, !info.identity.tabs,
           let m = BrowserMethod(rawValue: method), [.tabs, .newTab, .selectTab, .closeTab].contains(m) {
            guard m == .tabs else { throw HubError.browser("\(info.identity.name) has one tab") }
            return .object(["tabs": .array([.object([
                "id": .string("main"), "url": .string(info.url), "title": .string(info.title),
                "loading": .bool(info.loading), "active": .bool(true),
            ])])])
        }
        let result = try await send(to: id, method: method, params: params, timeout: timeout,
                                    agent: forAgent ? agent : nil)
        // Tell the agent about a tab the page opened while it worked.
        guard forAgent, let opened = connections[id]?.tabOpened else { return result }
        connections[id]?.tabOpened = nil
        guard case .object(var fields) = result else { return result }
        fields["tabOpened"] = .object(["id": .string(opened.id), "url": .string(opened.url)])
        return .object(fields)
    }

    private func send(to id: String, method: String, params: [String: JSONValue],
                      timeout: Duration, agent: AgentInfo? = nil) async throws -> JSONValue {
        nextCall += 1
        let n = nextCall
        connections[id]?.info.lastCommand = Date()
        guard let transport = connections[id]?.transport, let name = connections[id]?.info.identity.name else {
            throw HubError.noBrowser
        }
        var call = Frame.call(id: n, method: method, params: .object(params))
        call.agent = agent
        let frame = try FrameCoder.encode(call)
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

    /// Tells a browser what an agent is doing, beyond what its calls show
    /// (waiting for a review, finished).
    public func tellAgentState(browser: String? = nil, agent: AgentInfo, state: AgentState, tab: String? = nil,
                               note: String? = nil) async throws {
        let id = try pick(browser)
        guard let transport = connections[id]?.transport else { throw HubError.noBrowser }
        try await transport.send(FrameCoder.encode(.agentState(agent, state: state, tab: tab, note: note)))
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

    // MARK: Viewers

    /// Runs one viewer's connection until it ends (see PROTOCOL.md, Viewers).
    public func serveViewer(_ transport: any AgentBrowserTransport) async {
        let key = UUID()
        let outbox = ViewerOutbox(transport) { [weak self] browser, frame in
            Task { await self?.frameWritten(frame, of: browser) }
        }
        viewers[key] = Viewer(outbox: outbox)
        outbox.send(.browserList(browsers().map(\.summary)))
        while let text = try? await transport.receive(), let frame = try? FrameCoder.decode(text) {
            handleViewer(frame, from: key)
        }
        let watched = viewers.removeValue(forKey: key)?.subscriptions.keys.map { $0 } ?? []
        for id in watched { updateScreencast(id) }
    }

    /// How many viewers are connected.
    public var viewerCount: Int { viewers.count }

    private func handleViewer(_ f: Frame, from key: UUID) {
        guard let viewer = viewers[key], case .int(let n)? = f.id else { return }
        let outbox = viewer.outbox
        func reply(_ result: Result<JSONValue, Error>) {
            switch result {
            case .success(let v): outbox.send(.result(id: .int(n), result: v))
            case .failure(let e): outbox.send(.failure(id: .int(n), error: e.localizedDescription))
            }
        }
        switch f.type {
        case "list":
            reply(.success(.object(["browsers": Self.json(browsers().map(\.summary))])))
        case "subscribe":
            do {
                let id = try pickForViewer(f.browser)
                viewers[key]?.subscriptions[id] = .some(f.screencast)
                updateScreencast(id)
                reply(.success(Self.json(connections[id]!.info.summary)))
            } catch { reply(.failure(error)) }
        case "unsubscribe":
            if let id = try? pickForViewer(f.browser) {
                viewers[key]?.subscriptions[id] = nil
                updateScreencast(id)
            }
            reply(.success(.object([:])))
        case "call":
            let method = f.method ?? ""
            if let m = BrowserMethod(rawValue: method), BrowserMethod.agentOnly.contains(m) {
                return reply(.failure(HubError.agentOnly(method)))
            }
            let id: String
            do { id = try pickForViewer(f.browser) } catch { return reply(.failure(error)) }
            let params = f.params?.object ?? [:]
            Task {
                do { reply(.success(try await self.call(browser: id, method: method, params: params, forAgent: false))) }
                catch { reply(.failure(error)) }
            }
        default:
            reply(.failure(HubError.browser("unknown request \(f.type)")))
        }
    }

    private func pickForViewer(_ browser: String?) throws -> String {
        guard let browser, !browser.isEmpty else { throw HubError.viewerNeedsBrowser }
        return try pick(browser)
    }

    /// Passes a browser's events to the viewers subscribed to it.
    private func relay(_ f: Frame, from id: String) {
        guard ["page", "console", "viewport", "network", "tabs"].contains(f.type) else { return }
        var out = f.relayed(from: id)
        out.request = f.request?.summary
        for v in viewers.values where v.subscriptions[id] != nil { v.outbox.send(out) }
    }

    /// Sends every viewer the browser list: now, or for page changes at most
    /// once per browserListInterval.
    private func pushBrowsers(coalesced: Bool = false) {
        guard !viewers.isEmpty else { return }
        let now = ContinuousClock.now
        if coalesced, let last = lastBrowserPush, now - last < browserListInterval {
            guard !browserPushScheduled else { return }
            browserPushScheduled = true
            let wait = browserListInterval - (now - last)
            Task {
                try? await Task.sleep(for: wait)
                self.browserPushScheduled = false
                self.pushBrowsers()
            }
            return
        }
        lastBrowserPush = now
        let frame = Frame.browserList(browsers().map(\.summary))
        for v in viewers.values { v.outbox.send(frame) }
    }

    // MARK: Screencasts

    /// Starts, changes or stops a browser's screencast to suit its viewers.
    private func updateScreencast(_ id: String) {
        guard let c = connections[id] else { return }
        let wanted = viewers.values.compactMap { $0.subscriptions[id] ?? nil }
            .reduce(nil as ScreencastOptions?) { acc, next in acc.map { $0.merged(with: next) } ?? next }
        guard wanted != c.screencast else { return }
        connections[id]?.screencast = wanted
        if wanted == nil { connections[id]?.unacked = [] }
        let method = wanted == nil ? BrowserMethod.screencastStop : .screencastStart
        let params = wanted?.params ?? [:]
        Task { _ = try? await self.call(browser: id, method: method.rawValue, params: params, timeout: .seconds(10)) }
    }

    private func frameArrived(_ f: Frame, from id: String) {
        guard let n = f.frameId else { return }
        let targets = viewers.values.filter { ($0.subscriptions[id] ?? nil) != nil }
        guard !targets.isEmpty else { return acknowledge(n, of: id) }
        connections[id]?.unacked.insert(n)
        let frame = f.relayed(from: id)
        for v in targets { v.outbox.sendFrame(frame, browser: id, frameId: n) }
        Task {
            try? await Task.sleep(for: .seconds(1))
            self.frameTimedOut(n, of: id)
        }
    }

    /// A viewer got a frame: the browser may paint the next one. Older frames
    /// that viewers skipped are acknowledged with it.
    private func frameWritten(_ n: Int, of id: String) {
        guard let unacked = connections[id]?.unacked else { return }
        for m in unacked where m <= n { acknowledge(m, of: id) }
    }

    private func frameTimedOut(_ n: Int, of id: String) {
        if connections[id]?.unacked.contains(n) == true { acknowledge(n, of: id) }
    }

    private func acknowledge(_ n: Int, of id: String) {
        connections[id]?.unacked.remove(n)
        guard let transport = connections[id]?.transport, let text = try? FrameCoder.encode(.screencastAck(frameId: n)) else { return }
        Task { try? await transport.send(text) }
    }

    private static func json<T: Encodable>(_ value: T) -> JSONValue {
        guard let data = try? JSONEncoder().encode(value) else { return .null }
        return (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
    }
}

/// One viewer's outgoing frames, written in order by a single writer. Each
/// browser's screencast keeps only its newest unsent frame, so a slow viewer
/// skips frames instead of falling behind.
final class ViewerOutbox: @unchecked Sendable {
    private let transport: any AgentBrowserTransport
    private let written: @Sendable (String, Int) -> Void
    private let lock = NSLock()
    private var events: [String] = []
    private var frames: [String: (Int, String)] = [:]
    private var lastFrame: [String: Int] = [:]
    private var draining = false

    init(_ transport: any AgentBrowserTransport, written: @escaping @Sendable (_ browser: String, _ frameId: Int) -> Void) {
        self.transport = transport
        self.written = written
    }

    func send(_ frame: Frame) {
        guard let text = try? FrameCoder.encode(frame) else { return }
        lock.withLock { events.append(text) }
        pump()
    }

    func sendFrame(_ frame: Frame, browser: String, frameId: Int) {
        guard let text = try? FrameCoder.encode(frame) else { return }
        lock.withLock {
            guard frameId > (lastFrame[browser] ?? .min), frameId > (frames[browser]?.0 ?? .min) else { return }
            frames[browser] = (frameId, text)
        }
        pump()
    }

    private func pump() {
        let start = lock.withLock { () -> Bool in
            if draining { return false }
            draining = true
            return true
        }
        if start { Task { await drain() } }
    }

    private enum Next { case event(String), frame(String, Int, String), done }

    private func drain() async {
        while true {
            let next: Next = lock.withLock {
                if !events.isEmpty { return .event(events.removeFirst()) }
                if let (browser, (n, text)) = frames.first {
                    frames[browser] = nil
                    lastFrame[browser] = n
                    return .frame(browser, n, text)
                }
                draining = false
                return .done
            }
            switch next {
            case .event(let text):
                try? await transport.send(text)
            case .frame(let browser, let n, let text):
                if (try? await transport.send(text)) != nil { written(browser, n) }
            case .done:
                return
            }
        }
    }
}
