import Foundation

/// A connection that carries text frames between a browser and a hub. The
/// embedder owns how it's made (a URL, an SSH channel, a proxy), so the
/// client and hub never decide that themselves.
public protocol AgentBrowserTransport: Sendable {
    func send(_ text: String) async throws
    /// The next frame; throws when the connection is gone.
    func receive() async throws -> String
    func close() async
}

public enum TransportError: Error, LocalizedError, Sendable {
    case closed
    case notText

    public var errorDescription: String? {
        switch self {
        case .closed: return "The connection closed."
        case .notText: return "Received a frame that isn't text."
        }
    }
}

/// A websocket transport over URLSession. Pass your own session to route it
/// (a proxy configuration, custom trust, a tunnel).
public final class WebSocketTransport: AgentBrowserTransport, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private var keepalive: Task<Void, Never>?

    /// - Parameters:
    ///   - url: the hub's websocket URL, token included if it needs one.
    ///   - session: the session to open it with; `.shared` by default.
    ///   - maximumMessageSize: large enough for full-page screenshots.
    ///   - pingInterval: how often to check the hub still answers; nil never
    ///     checks. A connection whose far end vanished without closing it (a
    ///     restarted hub behind a tunnel, a network change, a sleeping
    ///     machine) otherwise looks open forever.
    ///   - pingTimeout: how long a ping may go unanswered before the
    ///     connection is given up.
    public init(url: URL, session: URLSession = .shared, maximumMessageSize: Int = 64 << 20,
                pingInterval: Duration? = .seconds(15), pingTimeout: Duration = .seconds(10)) {
        task = session.webSocketTask(with: url)
        task.maximumMessageSize = maximumMessageSize
        task.resume()
        if let pingInterval { startKeepalive(every: pingInterval, timeout: pingTimeout) }
    }

    /// Pings the hub; a ping unanswered in time closes the connection, so
    /// receive() throws and the caller can reconnect.
    private func startKeepalive(every interval: Duration, timeout: Duration) {
        let task = self.task
        keepalive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, task.state == .running else { return }
                // Whichever comes first: the pong, or the timeout. (Not a task
                // group: it would wait for a pong that never comes.)
                let answered = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                    let once = ResumeOnce(c)
                    task.sendPing { once.resume($0 == nil) }
                    Task {
                        try? await Task.sleep(for: timeout)
                        once.resume(false)
                    }
                }
                if !answered {
                    task.cancel(with: .goingAway, reason: nil)
                    return
                }
            }
        }
    }

    /// Connects to a hub with the `url` and `token` it publishes (the token
    /// goes in the query, as `?token=`).
    public convenience init(hubURL: URL, token: String, session: URLSession = .shared,
                            pingInterval: Duration? = .seconds(15), pingTimeout: Duration = .seconds(10)) {
        var comps = URLComponents(url: hubURL, resolvingAgainstBaseURL: false)!
        comps.queryItems = (comps.queryItems ?? []) + [URLQueryItem(name: "token", value: token)]
        self.init(url: comps.url!, session: session, pingInterval: pingInterval, pingTimeout: pingTimeout)
    }

    public init(request: URLRequest, session: URLSession = .shared, maximumMessageSize: Int = 64 << 20,
                pingInterval: Duration? = .seconds(15), pingTimeout: Duration = .seconds(10)) {
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = maximumMessageSize
        task.resume()
        if let pingInterval { startKeepalive(every: pingInterval, timeout: pingTimeout) }
    }

    public func send(_ text: String) async throws {
        try await task.send(.string(text))
    }

    public func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let s): return s
        case .data(let d):
            guard let s = String(data: d, encoding: .utf8) else { throw TransportError.notText }
            return s
        @unknown default: throw TransportError.notText
        }
    }

    public func close() async {
        keepalive?.cancel()
        task.cancel(with: .goingAway, reason: nil)
    }

    deinit { keepalive?.cancel() }
}

/// Resumes a continuation once, from whichever caller gets there first.
private final class ResumeOnce: @unchecked Sendable {
    private var continuation: CheckedContinuation<Bool, Never>?
    private let lock = NSLock()
    init(_ c: CheckedContinuation<Bool, Never>) { continuation = c }
    func resume(_ value: Bool) {
        let c = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            defer { continuation = nil }
            return continuation
        }
        c?.resume(returning: value)
    }
}

/// Encodes and decodes frames.
public enum FrameCoder {
    public static func encode(_ f: Frame) throws -> String {
        let data = try JSONEncoder().encode(f)
        return String(decoding: data, as: UTF8.self)
    }

    public static func decode(_ text: String) throws -> Frame {
        try JSONDecoder().decode(Frame.self, from: Data(text.utf8))
    }
}
