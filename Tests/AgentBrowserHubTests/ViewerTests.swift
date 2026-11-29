import AgentBrowserProtocol
import Foundation
import Testing
@testable import AgentBrowserHub

@Suite struct ViewerTests {
    @Test func getsTheBrowserListOnConnectAndOnChanges() async throws {
        let hub = AgentBrowserHub()
        let viewer = FakeViewer()
        viewer.connect(to: hub)
        #expect(await eventually { viewer.frames("browsers").first?.browsers == [] })
        let b = FakeBrowser(name: "chromium-1", headless: true, engine: "chromium")
        try await b.connect(to: hub)
        #expect(await eventually { viewer.frames("browsers").last?.browsers?.first?.name == "chromium-1" })
        let listed = try #require(viewer.frames("browsers").last?.browsers?.first)
        #expect(listed.engine == "chromium")
        #expect(listed.headless)
        await b.disconnect()
        #expect(await eventually { viewer.frames("browsers").last?.browsers == [] })
    }

    @Test func listsBrowsers() async throws {
        let hub = AgentBrowserHub()
        try await FakeBrowser(name: "Phone").connect(to: hub)
        let viewer = FakeViewer()
        viewer.connect(to: hub)
        let out = try await viewer.request { .list(id: $0) }
        #expect(out.result?["browsers"]?.array?.first?["engine"] == .string("webkit"))
    }

    @Test func coalescesPageChangesInTheList() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Phone")
        try await b.connect(to: hub)
        let viewer = FakeViewer()
        viewer.connect(to: hub)
        #expect(await eventually { viewer.frames("browsers").count == 1 })
        for i in 0..<20 { try await b.send(.page(url: "https://app.test/\(i)", title: "", loading: false)) }
        #expect(await eventually { viewer.frames("browsers").last?.browsers?.first?.url == "https://app.test/19" })
        #expect(viewer.frames("browsers").count <= 3)
    }

    @Test func relaysEventsFromSubscribedBrowsersOnly() async throws {
        let hub = AgentBrowserHub()
        let a = FakeBrowser(name: "Phone"), b = FakeBrowser(name: "Tablet")
        try await a.connect(to: hub)
        try await b.connect(to: hub)
        let viewer = FakeViewer()
        viewer.connect(to: hub)
        let sub = try await viewer.request { .subscribe(id: $0, browser: "Phone") }
        #expect(sub.result?["name"] == .string("Phone"))
        try await b.send(.console(level: "log", text: "tablet"))
        try await a.send(.console(level: "log", text: "phone"))
        try await a.send(.network(NetworkRequest(id: "r1", url: "https://app.test/", responseBody: "secret")))
        #expect(await eventually { viewer.frames("network").count == 1 })
        #expect(viewer.frames("console").map(\.text) == ["phone"])
        #expect(viewer.frames("console").first?.browser == a.id)
        #expect(viewer.frames("network").first?.request?.responseBody == nil)
    }

    @Test func forwardsCallsButNotReviewOrClose() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Phone") { method, _ in .success(.object(["did": .string(method)])) }
        try await b.connect(to: hub)
        let viewer = FakeViewer()
        viewer.connect(to: hub)
        let nav = try await viewer.request { .call(id: $0, browser: "Phone", method: "navigate", params: nil) }
        #expect(nav.result?["did"] == .string("navigate"))
        for m in ["review", "close"] {
            let out = try await viewer.request { .call(id: $0, browser: "Phone", method: m, params: nil) }
            #expect(out.error != nil)
        }
        let unnamed = try await viewer.request { .call(id: $0, browser: "", method: "page_info", params: nil) }
        #expect(unnamed.error != nil)
        #expect(b.calls.map(\.0) == ["navigate"])
    }

    @Test func runsAScreencastForItsViewers() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "chromium-1", engine: "chromium")
        try await b.connect(to: hub)
        let one = FakeViewer(), two = FakeViewer()
        one.connect(to: hub)
        two.connect(to: hub)
        _ = try await one.request { .subscribe(id: $0, browser: "chromium-1", screencast: ScreencastOptions(maxWidth: 800, quality: 50)) }
        #expect(await eventually { b.calls.last?.0 == "screencast_start" })
        _ = try await two.request { .subscribe(id: $0, browser: "chromium-1", screencast: ScreencastOptions(maxWidth: 1200)) }
        #expect(await eventually { b.calls.last?.1?["maxWidth"] == .number(1200) })
        #expect(b.calls.last?.1?["quality"] == .number(50))

        let meta = ScreencastMetadata(width: 1280, height: 800, deviceScaleFactor: 2)
        try await b.send(.screencastFrame(frameId: 1, data: "jpeg", metadata: meta))
        #expect(await eventually { one.frames("screencast_frame").count == 1 && two.frames("screencast_frame").count == 1 })
        #expect(one.frames("screencast_frame").first?.data == "jpeg")
        #expect(one.frames("screencast_frame").first?.browser == b.id)
        #expect(await eventually { b.acks == [1] })

        _ = try await one.request { .unsubscribe(id: $0, browser: "chromium-1") }
        await two.disconnect()
        #expect(await eventually { b.calls.last?.0 == "screencast_stop" })
        // Nobody's watching: acknowledged straight away.
        try await b.send(.screencastFrame(frameId: 2, data: "jpeg", metadata: meta))
        #expect(await eventually { b.acks == [1, 2] })
        #expect(one.frames("screencast_frame").count == 1)
    }

    @Test func subscribingWithoutAScreencastStartsNone() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Phone")
        try await b.connect(to: hub)
        let viewer = FakeViewer()
        viewer.connect(to: hub)
        _ = try await viewer.request { .subscribe(id: $0, browser: "Phone") }
        try await Task.sleep(for: .milliseconds(50))
        #expect(b.calls.isEmpty)
    }
}
