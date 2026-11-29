import AgentBrowserProtocol
import Foundation

/// The viewer side of the protocol: lists a hub's browsers, follows one's
/// page and screencast, and uses it (see PROTOCOL.md, Viewers). It knows
/// nothing about drawing; the embedder shows the frames and turns gestures
/// into input events.
///
///     let viewer = AgentBrowserViewer(transport: WebSocketTransport(hubURL: viewURL, token: token))
///     Task { try await viewer.run() }
///     for await event in await viewer.events() { … }
///     let browser = try await viewer.subscribe("br-…", screencast: ScreencastOptions(maxWidth: 1200))
///     try await viewer.dispatch(browser.id, InputEvent.click(x: 40, y: 80))
public actor AgentBrowserViewer {
    public struct ScreencastFrame: Sendable {
        public let frameId: Int
        public let jpeg: Data
        public let metadata: ScreencastMetadata
    }

    public enum Event: Sendable {
        /// Every browser the hub has, on connecting and when the list changes.
        case browsers([BrowserSummary])
        case page(browser: String, url: String, title: String, loading: Bool)
        case console(browser: String, level: String, text: String)
        case viewport(browser: String, Viewport)
        /// Without headers and bodies; ask the browser's agent-facing tools
        /// for those.
        case network(browser: String, NetworkRequest)
        case frame(browser: String, ScreencastFrame)
        case disconnected(String?)
    }

    public struct Failure: LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    private let transport: any AgentBrowserTransport
    private var continuations: [UUID: AsyncStream<Event>.Continuation] = [:]
    private var pending: [Int: CheckedContinuation<Frame, Error>] = [:]
    private var nextID = 0
    private var closed = false
    public private(set) var browsers: [BrowserSummary] = []

    /// - Parameter transport: a connection to the hub's `/view` endpoint.
    public init(transport: any AgentBrowserTransport) {
        self.transport = transport
    }

    /// A new stream of events from now on.
    public func events() -> AsyncStream<Event> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.onTermination = { _ in Task { await self.drop(id) } }
        }
    }

    private func drop(_ id: UUID) { continuations[id] = nil }

    private func emit(_ e: Event) {
        for c in continuations.values { c.yield(e) }
    }

    /// Reads from the hub until the connection ends, then throws its error.
    /// Requests can be made as soon as this starts.
    public func run() async throws {
        do {
            while true {
                handle(try FrameCoder.decode(try await transport.receive()))
            }
        } catch {
            closed = true
            for waiter in pending.values { waiter.resume(throwing: error) }
            pending = [:]
            emit(.disconnected(error.localizedDescription))
            for c in continuations.values { c.finish() }
            throw error
        }
    }

    public func disconnect() async {
        await transport.close()
    }

    private func handle(_ f: Frame) {
        if f.type == "result", case .int(let n)? = f.id {
            pending.removeValue(forKey: n)?.resume(returning: f)
            return
        }
        let b = f.browser ?? ""
        switch f.type {
        case "browsers":
            browsers = f.browsers ?? []
            emit(.browsers(browsers))
        case "page":
            emit(.page(browser: b, url: f.url ?? "", title: f.title ?? "", loading: f.loading ?? false))
        case "console":
            emit(.console(browser: b, level: f.level ?? "log", text: f.text ?? ""))
        case "viewport":
            emit(.viewport(browser: b, Viewport(width: f.width ?? 0, height: f.height ?? 0)))
        case "network":
            if let r = f.request { emit(.network(browser: b, r)) }
        case "screencast_frame":
            guard let n = f.frameId, let meta = f.metadata, let jpeg = Data(base64Encoded: f.data ?? "") else { return }
            emit(.frame(browser: b, ScreencastFrame(frameId: n, jpeg: jpeg, metadata: meta)))
        default:
            break
        }
    }

    private func request(_ make: (Int) -> Frame) async throws -> JSONValue {
        guard !closed else { throw TransportError.closed }
        nextID += 1
        let id = nextID
        let text = try FrameCoder.encode(make(id))
        let reply: Frame = try await withCheckedThrowingContinuation { c in
            pending[id] = c
            Task {
                do { try await transport.send(text) } catch { self.fail(id, error) }
            }
        }
        if let error = reply.error { throw Failure(message: error) }
        return reply.result ?? .object([:])
    }

    private func fail(_ id: Int, _ error: Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    public func list() async throws -> [BrowserSummary] {
        try Self.decode([BrowserSummary].self, try await request { .list(id: $0) }["browsers"] ?? .array([]))
    }

    /// Follows a browser (by id or name): its events, and with `screencast`
    /// its frames.
    @discardableResult
    public func subscribe(_ browser: String, screencast: ScreencastOptions? = nil) async throws -> BrowserSummary {
        try Self.decode(BrowserSummary.self, try await request { .subscribe(id: $0, browser: browser, screencast: screencast) })
    }

    public func unsubscribe(_ browser: String) async throws {
        _ = try await request { .unsubscribe(id: $0, browser: browser) }
    }

    /// Calls any method but `review` and `close` on a browser.
    public func call(_ browser: String, _ method: String, _ params: [String: JSONValue] = [:]) async throws -> JSONValue {
        try await request { .call(id: $0, browser: browser, method: method, params: .object(params)) }
    }

    public func call(_ browser: String, _ method: BrowserMethod, _ params: [String: JSONValue] = [:]) async throws -> JSONValue {
        try await call(browser, method.rawValue, params)
    }

    public func dispatch(_ browser: String, _ events: [InputEvent]) async throws {
        _ = try await call(browser, .dispatchInput, InputEvent.params(events))
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ value: JSONValue) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }
}
