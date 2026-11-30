import Foundation
import Testing
@testable import AgentBrowserProtocol

@Suite struct ScreencastTests {
    @Test func helloCarriesTheEngine() throws {
        let me = BrowserIdentity(name: "chromium-1", device: "mac", headless: true, engine: "chromium",
                                 viewport: Viewport(width: 1280, height: 800))
        let back = try FrameCoder.decode(try FrameCoder.encode(.hello(me)))
        #expect(back.identity?.engine == "chromium")
        let webkit = BrowserIdentity(name: "Phone", device: "iphone", viewport: Viewport(width: 1, height: 1))
        #expect(!(try FrameCoder.encode(.hello(webkit))).contains("engine"))
    }

    @Test func framesRoundTrip() throws {
        let meta = ScreencastMetadata(width: 1280, height: 800, deviceScaleFactor: 2, scrollY: 640, timestamp: 1)
        let back = try FrameCoder.decode(try FrameCoder.encode(.screencastFrame(frameId: 3, data: "abc", metadata: meta)))
        #expect(back.type == "screencast_frame")
        #expect(back.frameId == 3)
        #expect(back.metadata == meta)
        let ack = try FrameCoder.encode(.screencastAck(frameId: 3))
        let obj = try JSONSerialization.jsonObject(with: Data(ack.utf8)) as! [String: Any]
        #expect(Set(obj.keys) == ["type", "frameId"])
    }

    @Test func inputEventsUseWireNames() throws {
        let params = InputEvent.params(InputEvent.click(x: 10, y: 20, modifiers: [.shift]) +
                                       [.key("down", key: "Enter", keyCode: 13)])
        let events = params["events"]?.array ?? []
        #expect(events.count == 3)
        #expect(events[0]["kind"] == .string("mouse"))
        #expect(events[0]["type"] == .string("pressed"))
        #expect(events[0]["modifiers"] == .number(8))
        #expect(events[2]["keyCode"] == .number(13))
        #expect(events[2]["points"] == nil)
    }

    @Test func mergedOptionsTakeTheMostDemanding() {
        let a = ScreencastOptions(maxWidth: 800, quality: 50, everyNthFrame: 2)
        let b = ScreencastOptions(maxWidth: 1200, maxHeight: 900, everyNthFrame: 1)
        let m = a.merged(with: b)
        #expect(m == ScreencastOptions(maxWidth: 1200, maxHeight: 900, quality: 50, everyNthFrame: 1))
        #expect(ScreencastOptions(params: m.params) == m)
    }

    @Test func viewerFramesNameTheirBrowser() throws {
        let call = try FrameCoder.decode(try FrameCoder.encode(
            .call(id: 4, browser: "br-1", method: "navigate", params: .object(["url": .string("https://a.test/")]))))
        #expect(call.type == "call")
        #expect(call.browser == "br-1")
        let sub = try FrameCoder.decode(try FrameCoder.encode(.subscribe(id: 5, browser: "br-1", screencast: ScreencastOptions(quality: 70))))
        #expect(sub.screencast?.quality == 70)
        let relayed = Frame.page(url: "https://a.test/", title: "A", loading: false).relayed(from: "br-1")
        #expect(relayed.browser == "br-1")
    }

    @Test func summariesDefaultToWebKit() {
        let s = BrowserSummary(id: "br-1", identity: BrowserIdentity(name: "Phone", device: "iphone", viewport: Viewport(width: 1, height: 1)))
        #expect(s.engine == "webkit")
    }

    @Test func summariesFillInWhatAHubLeavesOut() throws {
        let text = #"{"id":"br-1","name":"Butler on DDM1","device":"mac","viewport":{"width":1280,"height":800},"connectedAt":"2026-11-29T21:27:04-05:00"}"#
        let s = try JSONDecoder().decode(BrowserSummary.self, from: Data(text.utf8))
        #expect(s.engine == "webkit")
        #expect(!s.headless)
        #expect(s.url == "")
        let chromium = try JSONDecoder().decode(BrowserSummary.self, from: Data(#"{"id":"br-2","engine":"chromium","headless":true}"#.utf8))
        #expect(chromium.engine == "chromium")
        #expect(chromium.headless)
        #expect(chromium.name == "br-2")
    }

    @Test func viewersCantReviewOrClose() {
        #expect(BrowserMethod.agentOnly == [.review, .close])
    }
}
