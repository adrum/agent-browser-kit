import AgentBrowserProtocol
import Foundation
import Testing
@testable import AgentBrowserHub

@Suite struct AgentTests {
    @Test func classifiesClients() {
        #expect(AgentInfo.kind(forClientName: "claude-code") == "claude")
        #expect(AgentInfo.kind(forClientName: "codex-mcp-client") == "codex")
        #expect(AgentInfo.kind(forClientName: "Cursor") == "cursor")
        #expect(AgentInfo.kind(forClientName: "my-script") == "other")
        #expect(AgentInfo(kind: "other", name: "my-script").displayName == "my-script")
    }

    @Test func callsCarryTheAgentAndStatesTravel() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Phone")
        try await b.connect(to: hub)
        let claude = AgentInfo(kind: "claude", name: "claude-code", session: "s1")
        _ = try await hub.call(method: "page_info", agent: claude)
        #expect(b.frames.last { $0.type == "call" }?.agent == claude)
        // A viewer's call never carries one.
        let viewer = FakeViewer()
        viewer.connect(to: hub)
        _ = try await viewer.request { .call(id: $0, browser: "Phone", method: "page_info", params: nil) }
        #expect(b.frames.last { $0.type == "call" }?.agent == nil)
        try await hub.tellAgentState(agent: claude, state: .waiting, tab: "t2", note: "Review requested")
        #expect(await eventually { b.frames.contains { $0.type == "agent" && $0.state == "waiting" && $0.tab == "t2" } })
    }
}
