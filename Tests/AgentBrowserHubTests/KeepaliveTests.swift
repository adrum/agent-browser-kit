import AgentBrowserProtocol
import CryptoKit
import Foundation
import Network
import Testing
@testable import AgentBrowserHub

@Suite struct KeepaliveTests {
    /// A server that accepts the websocket upgrade and then never answers,
    /// like a hub that vanished behind a tunnel that didn't notice.
    final class SilentServer: @unchecked Sendable {
        let listener: NWListener
        var connections: [NWConnection] = []
        init() throws {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            listener = try NWListener(using: params)
            listener.newConnectionHandler = { [unowned self] c in
                self.connections.append(c)
                c.start(queue: .global())
                c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
                    let head = String(decoding: data ?? Data(), as: UTF8.self)
                    let key = head.components(separatedBy: "\r\n")
                        .first { $0.lowercased().hasPrefix("sec-websocket-key:") }?
                        .split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? ""
                    let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)))
                        .base64EncodedString()
                    let reply = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
                    c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
                    // Then nothing: no pongs, no frames, no close.
                }
            }
            listener.start(queue: .global())
        }
        var port: UInt16? { listener.port?.rawValue }
        func stop() { listener.cancel(); connections.forEach { $0.cancel() } }
    }

    @Test func givesUpOnAHubThatStopsAnswering() async throws {
        let server = try SilentServer()
        defer { server.stop() }
        for _ in 0..<100 where server.port == nil || server.port == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let url = URL(string: "ws://127.0.0.1:\(server.port!)/connect")!
        let transport = WebSocketTransport(url: url, pingInterval: .milliseconds(200), pingTimeout: .milliseconds(300))
        let started = ContinuousClock.now
        await #expect(throws: (any Error).self) { _ = try await transport.receive() }
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test func keepsAHealthyConnectionOpen() async throws {
        let hub = AgentBrowserHub()
        let server = try WebSocketHubServer(hub: hub)
        try await server.start()
        defer { server.stop() }
        let info = try #require(server.connectionInfo)
        let transport = WebSocketTransport(hubURL: URL(string: info.url)!, token: info.token,
                                           pingInterval: .milliseconds(100), pingTimeout: .milliseconds(500))
        try await transport.send(FrameCoder.encode(.hello(BrowserIdentity(name: "Pinged", device: "mac",
                                                                         viewport: Viewport(width: 1, height: 1)))))
        _ = try await transport.receive() // welcome
        // URLSession hands over a pong only while a receive is pending, as
        // one always is in a client's run loop.
        let reading = Task { while (try? await transport.receive()) != nil {} }
        try await Task.sleep(for: .milliseconds(800)) // several pings, all answered
        #expect(await hub.browsers().map(\.identity.name) == ["Pinged"])
        await transport.close()
        reading.cancel()
    }
}
