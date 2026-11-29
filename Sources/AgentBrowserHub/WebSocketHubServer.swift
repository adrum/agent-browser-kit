import AgentBrowserProtocol
import CryptoKit
import Foundation
import Network

/// A websocket listener for an AgentBrowserHub, on loopback by default.
///
/// Browsers connect to `ws://127.0.0.1:<port>/connect?token=<token>`, and
/// viewers to `/view` with the same token. The
/// token is the only check, so keep it where only the user can read it
/// (`connectionInfo` is the document to write there). A browser on another
/// machine reaches the hub through a tunnel, such as an SSH port forward or a
/// VPN, so nothing listens beyond loopback unless you choose otherwise.
///
/// It handles the HTTP upgrade itself, rather than with Network.framework's
/// websocket protocol, because that hides the request path and query from
/// the server, and the token travels in the query.
public final class WebSocketHubServer: @unchecked Sendable {
    /// What a browser needs to connect: write it to a file only the user can
    /// read.
    public struct ConnectionInfo: Codable, Sendable {
        public var url: String
        public var token: String
    }

    public let hub: AgentBrowserHub
    public let token: String
    private let listener: NWListener
    private let loopbackOnly: Bool
    private let queue = DispatchQueue(label: "agent-browser-hub")

    /// - Parameters:
    ///   - token: nil makes a random one.
    ///   - port: 0 for any free port.
    ///   - loopbackOnly: listen on 127.0.0.1 only (the default).
    public init(hub: AgentBrowserHub, token: String? = nil, port: UInt16 = 0, loopbackOnly: Bool = true) throws {
        self.hub = hub
        self.token = token ?? Self.randomToken()
        self.loopbackOnly = loopbackOnly
        let params = NWParameters.tcp
        let nwPort = NWEndpoint.Port(rawValue: port) ?? .any
        if loopbackOnly {
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
            listener = try NWListener(using: params)
        } else {
            listener = try NWListener(using: params, on: nwPort)
        }
    }

    /// The port it's listening on, once started.
    public var port: UInt16? { listener.port?.rawValue }

    /// Where to connect, once started.
    public var connectionInfo: ConnectionInfo? {
        guard let port else { return nil }
        return ConnectionInfo(url: "ws://127.0.0.1:\(port)/connect", token: token)
    }

    /// Starts listening; returns once ready.
    public func start() async throws {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: self.queue)
            Task { await self.accept(connection) }
        }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { c.resume() }
                case .failed(let e): once.run { c.resume(throwing: e) }
                case .cancelled: once.run { c.resume(throwing: TransportError.closed) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func stop() { listener.cancel() }

    private func accept(_ connection: NWConnection) async {
        let socket = RawSocket(connection)
        guard let request = try? await socket.readHTTPHead(), let key = request.headers["sec-websocket-key"],
              request.headers["upgrade"]?.lowercased() == "websocket" else {
            await socket.respond(status: "400 Bad Request")
            return
        }
        guard request.path == "/connect" || request.path == "/view",
              Self.constantTimeEqual(request.query["token"] ?? "", token) else {
            await socket.respond(status: "401 Unauthorized")
            return
        }
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)))
            .base64EncodedString()
        let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
            "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
        guard (try? await socket.write(Data(response.utf8))) != nil else { return connection.cancel() }
        let transport = ServerWebSocketTransport(socket)
        if request.path == "/view" { await hub.serveViewer(transport) } else { await hub.serve(transport) }
    }

    static func randomToken() -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

private final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func run(_ f: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return }
        done = true
        f()
    }
}

/// Buffered reads and writes over a TCP connection.
final class RawSocket: @unchecked Sendable {
    struct Head {
        var path: String
        var query: [String: String]
        var headers: [String: String]
    }

    let connection: NWConnection
    private var buffer = Data()

    init(_ connection: NWConnection) { self.connection = connection }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            })
        }
    }

    private func fill() async throws {
        let chunk: Data = try await withCheckedThrowingContinuation { c in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
                if let error { return c.resume(throwing: error) }
                if let data, !data.isEmpty { return c.resume(returning: data) }
                c.resume(throwing: done ? TransportError.closed : TransportError.closed)
            }
        }
        buffer.append(chunk)
    }

    func read(_ n: Int) async throws -> Data {
        while buffer.count < n { try await fill() }
        let out = buffer.prefix(n)
        buffer.removeFirst(n)
        return Data(out)
    }

    func readHTTPHead(limit: Int = 16 << 10) async throws -> Head {
        let end = Data("\r\n\r\n".utf8)
        while buffer.range(of: end) == nil {
            guard buffer.count < limit else { throw TransportError.closed }
            try await fill()
        }
        let r = buffer.range(of: end)!
        let text = String(decoding: buffer[..<r.lowerBound], as: UTF8.self)
        buffer.removeSubrange(..<r.upperBound)
        var lines = text.components(separatedBy: "\r\n")
        let parts = lines.removeFirst().split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET", let comps = URLComponents(string: String(parts[1])) else {
            throw TransportError.closed
        }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return Head(path: comps.path, query: query, headers: headers)
    }

    func respond(status: String) async {
        _ = try? await write(Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
        connection.cancel()
    }
}

/// The server side of a websocket (RFC 6455): text messages, with
/// fragmentation, ping/pong and close handled here.
final class ServerWebSocketTransport: AgentBrowserTransport, @unchecked Sendable {
    private let socket: RawSocket
    private let maximumMessageSize: Int
    private let writeLock = AsyncLock()

    init(_ socket: RawSocket, maximumMessageSize: Int = 64 << 20) {
        self.socket = socket
        self.maximumMessageSize = maximumMessageSize
    }

    func send(_ text: String) async throws {
        try await writeFrame(opcode: 0x1, payload: Data(text.utf8))
    }

    func receive() async throws -> String {
        var message = Data()
        var collecting = false
        while true {
            let head = try await socket.read(2)
            let fin = head[0] & 0x80 != 0, opcode = head[0] & 0x0F
            let masked = head[1] & 0x80 != 0
            var length = UInt64(head[1] & 0x7F)
            if length == 126 {
                length = try await socket.read(2).reduce(0) { $0 << 8 | UInt64($1) }
            } else if length == 127 {
                length = try await socket.read(8).reduce(0) { $0 << 8 | UInt64($1) }
            }
            guard masked, length <= UInt64(maximumMessageSize) else { throw TransportError.closed }
            let mask = try await socket.read(4)
            var payload = try await socket.read(Int(length))
            for i in payload.indices { payload[i] ^= mask[(i - payload.startIndex) % 4] }

            switch opcode {
            case 0x8: // close
                try? await writeFrame(opcode: 0x8, payload: payload.prefix(2))
                socket.connection.cancel()
                throw TransportError.closed
            case 0x9: // ping
                try await writeFrame(opcode: 0xA, payload: payload)
                continue
            case 0xA: // pong
                continue
            case 0x1, 0x2:
                guard !collecting else { throw TransportError.closed }
                message = payload
                collecting = !fin
            case 0x0:
                guard collecting else { throw TransportError.closed }
                message.append(payload)
                collecting = !fin
            default:
                throw TransportError.closed
            }
            guard message.count <= maximumMessageSize else { throw TransportError.closed }
            if !collecting { return String(decoding: message, as: UTF8.self) }
        }
    }

    func close() async {
        try? await writeFrame(opcode: 0x8, payload: Data([0x03, 0xE8]))
        socket.connection.cancel()
    }

    private func writeFrame(opcode: UInt8, payload: Data) async throws {
        var frame = Data([0x80 | opcode])
        switch payload.count {
        case ..<126: frame.append(UInt8(payload.count))
        case ...0xFFFF: frame.append(126); frame.append(contentsOf: withUnsafeBytes(of: UInt16(payload.count).bigEndian, Array.init))
        default: frame.append(127); frame.append(contentsOf: withUnsafeBytes(of: UInt64(payload.count).bigEndian, Array.init))
        }
        frame.append(payload)
        await writeLock.lock()
        do { try await socket.write(frame) } catch {
            await writeLock.unlock()
            throw error
        }
        await writeLock.unlock()
    }
}

/// Keeps concurrent writers from interleaving frames.
actor AsyncLock {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if !locked { locked = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func unlock() {
        if waiters.isEmpty { locked = false } else { waiters.removeFirst().resume() }
    }
}
