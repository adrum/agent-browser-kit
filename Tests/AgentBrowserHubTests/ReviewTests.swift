import AgentBrowserProtocol
import Foundation
import Testing
@testable import AgentBrowserHub

@Suite struct ReviewTests {
    @Test func deliversNowWhenABrowserIsConnected() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Phone")
        try await b.connect(to: hub)
        let r = try await hub.requestReview(url: "https://app.test/checkout", note: "Does this look right?")
        #expect(r.state == .delivered)
        #expect(r.deliveredTo == "Phone")
        #expect(b.calls.first?.0 == "review")
    }

    @Test func queuesUntilTheNamedBrowserConnects() async throws {
        let hub = AgentBrowserHub()
        let queued = try await hub.requestReview(browser: "Phone", url: "https://app.test/", note: "")
        #expect(queued.state == .queued)
        #expect(queued.expiresAt != nil)

        let other = FakeBrowser(name: "Tablet")
        try await other.connect(to: hub)
        try await Task.sleep(for: .milliseconds(50))
        #expect(other.calls.isEmpty)

        let phone = FakeBrowser(name: "Phone")
        try await phone.connect(to: hub)
        #expect(await eventually { await hub.reviewList(id: queued.id).first?.state == .delivered })
        #expect(phone.calls.map(\.0) == ["review"])
    }

    @Test func anyBrowserTakesAnUntargetedReview() async throws {
        let hub = AgentBrowserHub()
        let queued = try await hub.requestReview(url: "https://app.test/", note: "")
        let b = FakeBrowser(name: "Whoever")
        try await b.connect(to: hub)
        #expect(await eventually { await hub.reviewList(id: queued.id).first?.deliveredTo == "Whoever" })
    }

    @Test func expiresAfterTheTTL() async throws {
        let hub = AgentBrowserHub()
        let queued = try await hub.requestReview(browser: "Phone", url: "https://app.test/", note: "")
        await hub.expireReviews(asOf: Date().addingTimeInterval(3601))
        let r = await hub.reviewList(id: queued.id).first
        #expect(r?.state == .expired)
        #expect(r?.error != nil)
    }

    @Test func recordsARefusal() async throws {
        let hub = AgentBrowserHub()
        let b = FakeBrowser(name: "Phone") { _, _ in .failure("the user declined") }
        try await b.connect(to: hub)
        let r = try await hub.requestReview(url: "https://app.test/", note: "")
        #expect(r.state == .failed)
        #expect(r.error == "the user declined")
    }

    @Test func listsNewestFirst() async throws {
        let hub = AgentBrowserHub()
        let a = try await hub.requestReview(url: "https://app.test/a", note: "")
        try? await Task.sleep(for: .milliseconds(5))
        let b = try await hub.requestReview(url: "https://app.test/b", note: "")
        #expect(await hub.reviewList().map(\.id) == [b.id, a.id])
    }
}
