import AgentBrowserHub
import AgentBrowserProtocol
import Foundation

/// Two ends of an in-memory connection.
final class MemoryTransport: AgentBrowserTransport, @unchecked Sendable {
    private let inbox: AsyncStream<String>
    private var iterator: AsyncStream<String>.Iterator
    private let peer: AsyncStream<String>.Continuation
    private let own: AsyncStream<String>.Continuation

    private init(inbox: AsyncStream<String>, own: AsyncStream<String>.Continuation,
                 peer: AsyncStream<String>.Continuation) {
        self.inbox = inbox
        self.iterator = inbox.makeAsyncIterator()
        self.own = own
        self.peer = peer
    }

    static func pair() -> (MemoryTransport, MemoryTransport) {
        let (a, aIn) = AsyncStream<String>.makeStream()
        let (b, bIn) = AsyncStream<String>.makeStream()
        return (MemoryTransport(inbox: a, own: aIn, peer: bIn), MemoryTransport(inbox: b, own: bIn, peer: aIn))
    }

    func send(_ text: String) async throws { peer.yield(text) }

    func receive() async throws -> String {
        guard let next = await iterator.next() else { throw TransportError.closed }
        return next
    }

    func close() async {
        own.finish()
        peer.finish()
    }
}

/// A scripted browser: says hello, then answers calls with `answer`.
final class FakeBrowser: @unchecked Sendable {
    let transport: MemoryTransport
    let identity: BrowserIdentity
    private(set) var id: String?
    private let lock = NSLock()
    private var _calls: [(String, JSONValue?)] = []
    var calls: [(String, JSONValue?)] { lock.withLock { _calls } }
    let answer: @Sendable (String, JSONValue?) -> Result<JSONValue, String>

    init(name: String, headless: Bool = false, answer: @escaping @Sendable (String, JSONValue?) -> Result<JSONValue, String> = { _, _ in .success(.object([:])) }) {
        let (browserEnd, hubEnd) = MemoryTransport.pair()
        transport = browserEnd
        identity = BrowserIdentity(name: name, device: "iphone", remote: true, headless: headless,
                                   viewport: Viewport(width: 393, height: 852))
        self.answer = answer
        hubSide = hubEnd
    }

    let hubSide: MemoryTransport

    /// Connects to the hub and runs until the transport closes. Returns once
    /// welcomed.
    func connect(to hub: AgentBrowserHub) async throws {
        Task { await hub.serve(hubSide) }
        try await transport.send(FrameCoder.encode(.hello(identity)))
        let welcome = try FrameCoder.decode(try await transport.receive())
        guard welcome.type == "welcome", case .string(let id)? = welcome.id else { throw TransportError.closed }
        self.id = id
        Task {
            while let text = try? await transport.receive(), let f = try? FrameCoder.decode(text) {
                guard f.type == "call", let callID = f.id, let method = f.method else { continue }
                lock.withLock { _calls.append((method, f.params)) }
                switch answer(method, f.params) {
                case .success(let v): try? await transport.send(FrameCoder.encode(.result(id: callID, result: v)))
                case .failure(let e): try? await transport.send(FrameCoder.encode(.failure(id: callID, error: e)))
                }
            }
        }
    }

    func send(_ f: Frame) async throws { try await transport.send(FrameCoder.encode(f)) }

    func disconnect() async { await transport.close() }
}

extension String: @retroactive Error {}

/// Polls until `condition` holds or a second passes.
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<100 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}
