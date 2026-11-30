import AgentBrowserProtocol
import Foundation
import Testing
@testable import AgentBrowserHub

@Suite struct TabTests {
    @Test func helloAndTabsEventsRoundTrip() throws {
        let me = BrowserIdentity(name: "Mac", device: "mac", tabs: true, viewport: Viewport(width: 1, height: 1))
        #expect(try FrameCoder.decode(try FrameCoder.encode(.hello(me))).identity?.tabs == true)
        let plain = BrowserIdentity(name: "Phone", device: "iphone", viewport: Viewport(width: 1, height: 1))
        #expect(!(try FrameCoder.encode(.hello(plain))).contains("tabs"))
        let event = Frame.tabs([TabInfo(id: "t1", url: "https://a.test/", active: true)],
                               opened: TabOpened(id: "t1", url: "https://a.test/", by: "page"))
        let back = try FrameCoder.decode(try FrameCoder.encode(event))
        #expect(back.tabList?.first?.active == true)
        #expect(back.opened?.by == "page")
        #expect(BrowserMethod(rawValue: "new_tab") == .newTab)
    }

    @Test func answersForABrowserWithoutTabs() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Phone")
        try await b.connect(to: hub)
        try await b.send(.page(url: "https://app.test/", title: "App", loading: false))
        #expect(await eventually { await hub.browsers().first?.url == "https://app.test/" })
        let out = try await hub.call(method: "tabs")
        #expect(out["tabs"]?.array?.first?["id"] == .string("main"))
        #expect(out["tabs"]?.array?.first?["url"] == .string("https://app.test/"))
        await #expect(throws: AgentBrowserHub.HubError.self) { _ = try await hub.call(method: "new_tab") }
        #expect(b.calls.isEmpty)
    }

    @Test func passesTabMethodsToATabbedBrowser() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Mac", tabs: true) { m, _ in .success(.object(["did": .string(m)])) }
        try await b.connect(to: hub)
        _ = try await hub.call(method: "new_tab", params: ["url": .string("https://b.test/")])
        #expect(b.calls.map(\.0) == ["new_tab"])
    }

    @Test func tellsTheAgentAboutATabThePageOpened() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Mac", tabs: true) { _, _ in .success(.object(["ok": .bool(true)])) }
        try await b.connect(to: hub)
        try await b.send(.tabs([TabInfo(id: "t1"), TabInfo(id: "t2", url: "https://pay.test/", active: true)],
                               opened: TabOpened(id: "t2", url: "https://pay.test/", by: "page")))
        try await Task.sleep(for: .milliseconds(50))
        // A viewer's call leaves the notice for the agent.
        let viewer = FakeViewer()
        viewer.connect(to: hub)
        let seen = try await viewer.request { .call(id: $0, browser: "Mac", method: "page_info", params: nil) }
        #expect(seen.result?["tabOpened"] == nil)
        let first = try await hub.call(method: "page_info")
        #expect(first["tabOpened"]?["id"] == .string("t2"))
        #expect(first["ok"] == .bool(true))
        let second = try await hub.call(method: "page_info")
        #expect(second["tabOpened"] == nil)
    }
}
