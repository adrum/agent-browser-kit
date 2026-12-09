import Foundation
import Testing
@testable import AgentBrowserProtocol

@Suite struct ChecklistTests {
    @Test func readsAHubsChecklist() throws {
        let text = #"""
        {"type":"checklist","items":[
          {"id":"rv-12","url":"https://app.test/billing","note":"Check the totals","agent":"claude-code",
           "state":"delivered","verdict":null,"comment":null,"requestedAt":"2026-12-08T20:40:00-05:00"},
          {"id":"rv-11","url":"https://app.test/","note":"","agent":"codex","state":"checked","verdict":"problem",
           "comment":"Header overlaps","requestedAt":"2026-12-08T20:30:00.250-05:00"},
          {"id":"rv-10","url":"https://app.test/old","state":"someday","requestedAt":1765244400000}]}
        """#
        let frame = try FrameCoder.decode(text)
        let items = try #require(frame.items)
        #expect(items.map(\.id) == ["rv-12", "rv-11", "rv-10"])
        #expect(items[0].isOpen && items[0].agent == "claude-code" && items[0].verdict == nil)
        #expect(items[0].requestedAt == ISO8601DateFormatter().date(from: "2026-12-09T01:40:00Z"))
        #expect(items[1].state == .checked && items[1].verdict == .problem && items[1].comment == "Header overlaps")
        #expect(items[1].requestedAt != nil)
        // An unknown state reads as delivered; milliseconds read as a date.
        #expect(items[2].state == .delivered)
        #expect(items[2].requestedAt == Date(timeIntervalSince1970: 1_765_244_400))
    }

    @Test func checksAnItemOff() throws {
        let text = try FrameCoder.encode(.reviewDone(id: "rv-12", state: .problem, note: "Totals are off"))
        let back = try FrameCoder.decode(text)
        #expect(back.type == "review_done")
        #expect(back.id == .string("rv-12"))
        #expect(back.state == "problem")
        #expect(back.note == "Totals are off")
        #expect(text.contains(#""type":"review_done""#))
    }
}
