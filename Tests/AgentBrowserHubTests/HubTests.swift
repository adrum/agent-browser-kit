import AgentBrowserProtocol
import Foundation
import Testing
@testable import AgentBrowserHub

@Suite struct HubTests {
    @Test func listsConnectedBrowsersNewestFirst() async throws {
        let hub = AgentBrowserHub()
        let a = FakeBrowser(name: "Phone"), b = FakeBrowser(name: "Tablet")
        try await a.connect(to: hub)
        try await b.connect(to: hub)
        #expect(await hub.browsers().map(\.identity.name) == ["Tablet", "Phone"])
        await b.disconnect()
        #expect(await eventually { await hub.browsers().map(\.identity.name) == ["Phone"] })
    }

    @Test func relaysACallAndItsResult() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Phone") { method, params in
            guard method == "evaluate", case .object(let p)? = params, case .string(let s)? = p["script"] else {
                return .failure("unexpected")
            }
            return .success(.object(["value": .string("ran " + s)]))
        }
        try await b.connect(to: hub)
        let out = try await hub.call(method: "evaluate", params: ["script": .string("1+1")])
        #expect(out == .object(["value": .string("ran 1+1")]))
    }

    @Test func passesABrowserErrorThrough() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Phone") { _, _ in .failure("no such element") }
        try await b.connect(to: hub)
        await #expect(throws: AgentBrowserHub.HubError.self) {
            _ = try await hub.call(method: "element", params: [:])
        }
    }

    @Test func picksABrowserByName() async throws {
        let hub = AgentBrowserHub()
        let a = FakeBrowser(name: "Phone"), b = FakeBrowser(name: "Tablet")
        try await a.connect(to: hub)
        try await b.connect(to: hub)
        _ = try await hub.call(browser: "Phone", method: "page_info")
        #expect(a.calls.map(\.0) == ["page_info"])
        #expect(b.calls.isEmpty)
        await #expect(throws: AgentBrowserHub.HubError.self) { _ = try await hub.call(browser: "Watch", method: "page_info") }
    }

    @Test func failsWithNoBrowser() async {
        let hub = AgentBrowserHub()
        await #expect(throws: AgentBrowserHub.HubError.self) { _ = try await hub.call(method: "page_info") }
    }

    @Test func failsAPendingCallWhenTheBrowserDrops() async throws {
        let hub = AgentBrowserHub()
        // Never answers: holds the call open.
        let b = FakeBrowser(name: "Phone") { _, _ in .failure("") }
        // Swap in a browser that just doesn't reply by disconnecting mid-call.
        try await b.connect(to: hub)
        async let pending: JSONValue = hub.call(method: "navigate", timeout: .seconds(5))
        await b.disconnect()
        do {
            _ = try await pending
        } catch {
            // Either the browser's own (empty) error or the disconnect.
            #expect(error is AgentBrowserHub.HubError)
        }
    }

    @Test func timesOutASilentBrowser() async throws {
        let hub = AgentBrowserHub()
        let (browserEnd, hubEnd) = MemoryTransport.pair()
        Task { await hub.serve(hubEnd) }
        let me = BrowserIdentity(name: "Silent", device: "mac", viewport: Viewport(width: 1, height: 1))
        try await browserEnd.send(FrameCoder.encode(.hello(me)))
        _ = try await browserEnd.receive()
        await #expect(throws: AgentBrowserHub.HubError.self) {
            _ = try await hub.call(method: "page_info", timeout: .milliseconds(100))
        }
    }

    @Test func tracksPageConsoleAndNetwork() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Phone")
        try await b.connect(to: hub)
        try await b.send(.page(url: "https://app.test/", title: "App", loading: false))
        try await b.send(.console(level: "error", text: "boom"))
        try await b.send(.network(NetworkRequest(id: "r1", url: "https://app.test/api", status: nil)))
        try await b.send(.network(NetworkRequest(id: "r1", url: "https://app.test/api", status: 500, responseBody: "oops")))
        #expect(await eventually { await hub.browsers().first?.url == "https://app.test/" })
        #expect(await eventually { (try? await hub.network().first?.status) == 500 })
        let console = try await hub.console()
        #expect(console.map(\.text) == ["boom"])
        #expect(try await hub.console().isEmpty) // reading clears
        let list = try await hub.network()
        #expect(list.count == 1)
        #expect(list[0].responseBody == nil) // summaries drop bodies
        #expect(try await hub.networkRequest(id: "r1")?.responseBody == "oops")
    }

    @Test func capsTheConsoleBuffer() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Phone")
        try await b.connect(to: hub)
        for i in 0..<510 { try await b.send(.console(level: "log", text: "\(i)")) }
        #expect(await eventually { (try? await hub.console(clear: false).last?.text) == "509" })
        let all = try await hub.console()
        #expect(all.count == 500)
        #expect(all.first?.text == "10")
    }
}

@Suite struct HeadlessTests {
    @Test func neverPicksAHeadlessBrowserByDefault() async throws {
        let hub = AgentBrowserHub()
        let visible = FakeBrowser(name: "Phone")
        let headless = FakeBrowser(name: "agent-1", headless: true)
        try await visible.connect(to: hub)
        try await headless.connect(to: hub)
        _ = try await hub.call(method: "page_info")
        #expect(visible.calls.map(\.0) == ["page_info"])
        #expect(headless.calls.isEmpty)
        _ = try await hub.call(browser: "agent-1", method: "page_info")
        #expect(headless.calls.map(\.0) == ["page_info"])
    }

    @Test func withOnlyHeadlessBrowsersACallNeedsAName() async throws {
        let hub = AgentBrowserHub()
        try await FakeBrowser(name: "agent-1", headless: true).connect(to: hub)
        await #expect(throws: AgentBrowserHub.HubError.self) { _ = try await hub.call(method: "page_info") }
    }

    @Test func reviewsSkipHeadlessBrowsers() async throws {
        let hub = AgentBrowserHub()
        let headless = FakeBrowser(name: "agent-1", headless: true)
        try await headless.connect(to: hub)
        await #expect(throws: AgentBrowserHub.HubError.self) {
            _ = try await hub.requestReview(browser: "agent-1", url: "https://app.test/", note: "")
        }
        let queued = try await hub.requestReview(url: "https://app.test/", note: "")
        #expect(queued.state == .queued)
        try await Task.sleep(for: .milliseconds(50))
        #expect(headless.calls.isEmpty)
        try await FakeBrowser(name: "Phone").connect(to: hub)
        #expect(await eventually { await hub.reviewList(id: queued.id).first?.state == .delivered })
    }
}
