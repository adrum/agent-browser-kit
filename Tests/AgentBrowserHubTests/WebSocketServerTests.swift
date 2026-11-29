import AgentBrowserProtocol
import Foundation
import Testing
@testable import AgentBrowserHub

@Suite struct WebSocketServerTests {
    @Test func aClientConnectsWithTheTokenAndAnswersCalls() async throws {
        let hub = AgentBrowserHub()
        let server = try WebSocketHubServer(hub: hub)
        try await server.start()
        defer { server.stop() }
        let info = try #require(server.connectionInfo)

        let transport = WebSocketTransport(hubURL: URL(string: info.url)!, token: info.token)
        let me = BrowserIdentity(name: "Loopback", device: "mac", viewport: Viewport(width: 800, height: 600))
        try await transport.send(FrameCoder.encode(.hello(me)))
        let welcome = try FrameCoder.decode(try await transport.receive())
        #expect(welcome.type == "welcome")

        // Answer one call, with a payload big enough to need extended lengths.
        let big = String(repeating: "x", count: 70_000)
        Task {
            let call = try FrameCoder.decode(try await transport.receive())
            try await transport.send(FrameCoder.encode(.result(id: call.id!, result: .string(big))))
        }
        let out = try await hub.call(method: "page_content")
        #expect(out == .string(big))
        await transport.close()
        #expect(await eventually { await hub.browsers().isEmpty })
    }

    @Test func refusesABadToken() async throws {
        let server = try WebSocketHubServer(hub: AgentBrowserHub())
        try await server.start()
        defer { server.stop() }
        let info = try #require(server.connectionInfo)
        let transport = WebSocketTransport(hubURL: URL(string: info.url)!, token: "wrong")
        await #expect(throws: (any Error).self) { _ = try await transport.receive() }
    }

    @Test func comparesTokensWholly() {
        #expect(WebSocketHubServer.constantTimeEqual("abc", "abc"))
        #expect(!WebSocketHubServer.constantTimeEqual("abc", "abd"))
        #expect(!WebSocketHubServer.constantTimeEqual("abc", "ab"))
    }
}
