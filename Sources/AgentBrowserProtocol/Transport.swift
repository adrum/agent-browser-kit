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

    /// - Parameters:
    ///   - url: the hub's websocket URL, token included if it needs one.
    ///   - session: the session to open it with; `.shared` by default.
    ///   - maximumMessageSize: large enough for full-page screenshots.
    public init(url: URL, session: URLSession = .shared, maximumMessageSize: Int = 64 << 20) {
        task = session.webSocketTask(with: url)
        task.maximumMessageSize = maximumMessageSize
        task.resume()
    }

    /// Connects to a hub with the `url` and `token` it publishes (the token
    /// goes in the query, as `?token=`).
    public convenience init(hubURL: URL, token: String, session: URLSession = .shared) {
        var comps = URLComponents(url: hubURL, resolvingAgainstBaseURL: false)!
        comps.queryItems = (comps.queryItems ?? []) + [URLQueryItem(name: "token", value: token)]
        self.init(url: comps.url!, session: session)
    }

    public init(request: URLRequest, session: URLSession = .shared, maximumMessageSize: Int = 64 << 20) {
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = maximumMessageSize
        task.resume()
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
        task.cancel(with: .goingAway, reason: nil)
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
