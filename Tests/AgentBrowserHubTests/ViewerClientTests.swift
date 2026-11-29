import AgentBrowserProtocol
import AgentBrowserViewer
import Foundation
import Testing
@testable import AgentBrowserHub

/// The viewer client against the reference hub, over a real websocket.
@Suite struct ViewerClientTests {
    @Test func followsABrowserAndUsesIt() async throws {
        let hub = AgentBrowserHub()
        let server = try WebSocketHubServer(hub: hub)
        try await server.start()
        defer { server.stop() }
        let b = FakeBrowser(name: "chromium-1", engine: "chromium") { method, params in
            .success(.object(["did": .string(method), "n": .number(Double(params?["events"]?.array?.count ?? 0))]))
        }
        try await b.connect(to: hub)

        let info = try #require(server.connectionInfo)
        let url = URL(string: info.url.replacingOccurrences(of: "/connect", with: "/view"))!
        let viewer = AgentBrowserViewer(transport: WebSocketTransport(hubURL: url, token: info.token))
        let events = await viewer.events()
        Task { try? await viewer.run() }

        let listed = try await viewer.list()
        #expect(listed.map(\.engine) == ["chromium"])
        let followed = try await viewer.subscribe("chromium-1", screencast: ScreencastOptions(maxWidth: 640))
        #expect(followed.name == "chromium-1")
        #expect(await eventually { b.calls.last?.0 == "screencast_start" })

        try await viewer.dispatch(followed.id, InputEvent.click(x: 1, y: 2))
        #expect(b.calls.last?.0 == "dispatch_input")
        #expect(b.calls.last?.1?["events"]?.array?.count == 2)
        await #expect(throws: AgentBrowserViewer.Failure.self) { _ = try await viewer.call(followed.id, .close) }

        try await b.send(.screencastFrame(frameId: 1, data: Data([0xFF, 0xD8]).base64EncodedString(),
                                          metadata: ScreencastMetadata(width: 1280, height: 800, deviceScaleFactor: 2)))
        var got: AgentBrowserViewer.ScreencastFrame?
        for await e in events {
            if case .frame(let browser, let f) = e, browser == followed.id { got = f; break }
        }
        #expect(got?.jpeg == Data([0xFF, 0xD8]))
        #expect(got?.metadata.width == 1280)
        #expect(await eventually { b.acks == [1] })
        await viewer.disconnect()
    }

    @Test func refusesABadToken() async throws {
        let hub = AgentBrowserHub()
        let server = try WebSocketHubServer(hub: hub)
        try await server.start()
        defer { server.stop() }
        let url = URL(string: server.connectionInfo!.url.replacingOccurrences(of: "/connect", with: "/view"))!
        let viewer = AgentBrowserViewer(transport: WebSocketTransport(hubURL: url, token: "wrong"))
        await #expect(throws: (any Error).self) { try await viewer.run() }
        #expect(await hub.viewerCount == 0)
    }
}
