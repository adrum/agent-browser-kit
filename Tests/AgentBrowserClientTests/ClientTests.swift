#if os(macOS)
import AgentBrowserProtocol
import Foundation
import Testing
import WebKit
@testable import AgentBrowserClient

/// The hub's end of a connection, in memory.
final class Pipe: AgentBrowserTransport, @unchecked Sendable {
    private let inbox: AsyncStream<String>.Continuation
    private var iterator: AsyncStream<String>.Iterator
    let outbox: AsyncStream<String>.Continuation
    private let lock = NSLock()

    private init(inbox: AsyncStream<String>.Continuation, stream: AsyncStream<String>, outbox: AsyncStream<String>.Continuation) {
        self.inbox = inbox; self.iterator = stream.makeAsyncIterator(); self.outbox = outbox
    }

    static func pair() -> (Pipe, Pipe) {
        let (a, aIn) = AsyncStream<String>.makeStream(), (b, bIn) = AsyncStream<String>.makeStream()
        return (Pipe(inbox: aIn, stream: a, outbox: bIn), Pipe(inbox: bIn, stream: b, outbox: aIn))
    }

    func send(_ text: String) async throws { outbox.yield(text) }
    func receive() async throws -> String {
        guard let next = await iterator.next() else { throw TransportError.closed }
        return next
    }
    func close() async { inbox.finish(); outbox.finish() }
}

@MainActor
@Suite(.serialized) struct ClientTests {
    let window: NSWindow
    let webView: WKWebView
    let client: AgentBrowserClient
    let hub: Pipe

    init() async throws {
        client = AgentBrowserClient(identity: BrowserIdentity(name: "Test", device: "mac", viewport: Viewport(width: 400, height: 300)))
        let config = WKWebViewConfiguration()
        client.configure(config)
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = webView
        window.orderFrontRegardless()
        client.attach(webView)
        let (browserEnd, hubEnd) = Pipe.pair()
        hub = hubEnd
        let c = client
        Task { try? await c.run(browserEnd) }
        _ = try await hub.receive() // hello
        try await hub.send(FrameCoder.encode(.welcome(id: "br-test")))
        webView.loadHTMLString("""
            <body style="margin:0;height:2000px">
            <input id="name" style="position:absolute;left:10px;top:10px;width:200px;height:30px">
            <button id="go" style="position:absolute;left:10px;top:60px;width:100px;height:30px"
              onclick="this.textContent='clicked'">Go</button></body>
            """, baseURL: URL(string: "https://app.test/"))
        for _ in 0..<200 where webView.isLoading || webView.url == nil { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// Sends a call and returns its result, skipping events.
    func call(_ method: BrowserMethod, _ params: [String: JSONValue] = [:], id: Int = 1) async throws -> Frame {
        try await hub.send(FrameCoder.encode(.call(id: id, method: method.rawValue, params: .object(params))))
        while true {
            let f = try FrameCoder.decode(try await hub.receive())
            if f.type == "result", f.id == .int(id) { return f }
        }
    }

    func evaluate(_ js: String) async throws -> Any? { try await webView.evaluateJavaScript(js) }

    @Test func clicksAndTypes() async throws {
        let events = InputEvent.click(x: 50, y: 25) + [
            .key("down", key: "h", text: "h"), .key("up", key: "h"),
            .key("down", key: "i", text: "i"), .key("up", key: "i"),
            .key("down", key: "Backspace", keyCode: 8), .key("up", key: "Backspace", keyCode: 8),
        ] + InputEvent.click(x: 40, y: 75)
        let out = try await call(.dispatchInput, InputEvent.params(events))
        #expect(out.error == nil)
        #expect(out.result?["dispatched"] == .number(Double(events.count)))
        #expect(try await evaluate("document.getElementById('name').value") as? String == "h")
        #expect(try await evaluate("document.getElementById('go').textContent") as? String == "clicked")
    }

    @Test func showsTheAgentsCursorButNotInScreenshots() async throws {
        let click = try await call(.interactions, ["actions": .array([.object(["type": .string("click"), "selector": .string("#go")])])])
        #expect(click.error == nil)
        #expect(try await evaluate("document.querySelectorAll('[data-agent-cursor]').length > 0 ? 1 : 0") as? NSNumber == 1)
        #expect(try await evaluate("document.getElementById('go').textContent") as? String == "clicked")
        // DOM tools skip it.
        let dom = try await call(.dom, ["selector": .string("body"), "depth": .number(1)], id: 2)
        #expect(dom.result?["children"]?.array?.compactMap { $0["tag"]?.string } == ["input", "button"])
        // A screenshot hides it while capturing, then shows it again.
        _ = try await call(.screenshot, id: 3)
        #expect(try await evaluate("[...document.querySelectorAll('[data-agent-cursor]')].every(e => e.style.visibility === '') ? 1 : 0") as? NSNumber == 1)
    }

    @Test func headlessBrowsersShowNoCursor() async throws {
        client.identity.headless = true
        let out = try await call(.interactions, ["actions": .array([.object(["type": .string("click"), "selector": .string("#go")])])])
        #expect(out.error == nil)
        #expect(try await evaluate("document.querySelectorAll('[data-agent-cursor]').length") as? NSNumber == 0)
    }

    @Test func scrollsWithTheWheel() async throws {
        _ = try await call(.dispatchInput, InputEvent.params([.wheel(x: 200, y: 150, deltaX: 0, deltaY: 300)]))
        #expect((try await evaluate("scrollY") as? NSNumber)?.doubleValue == 300)
    }

    @Test func streamsFramesUntilStopped() async throws {
        let start = try await call(.screencastStart, ScreencastOptions(maxWidth: 200, quality: 50).params)
        #expect(start.error == nil)
        var frames: [Frame] = []
        while frames.count < 2 {
            let f = try FrameCoder.decode(try await hub.receive())
            guard f.type == "screencast_frame" else { continue }
            frames.append(f)
            try await hub.send(FrameCoder.encode(.screencastAck(frameId: f.frameId!)))
        }
        let first = try #require(frames.first)
        #expect(first.metadata?.width == 400)
        #expect(first.metadata?.height == 300)
        let jpeg = try #require(Data(base64Encoded: first.data ?? ""))
        #expect(jpeg.starts(with: [0xFF, 0xD8]))
        #expect(frames[1].frameId! > first.frameId!)
        let stop = try await call(.screencastStop, id: 2)
        #expect(stop.error == nil)
    }

    @Test func pausesWithoutAcknowledgments() async throws {
        _ = try await call(.screencastStart)
        // Read everything for a while without acknowledging anything.
        let hub = self.hub
        let reader = Task { () -> Int in
            var frames = 0
            while let text = try? await hub.receive(), let f = try? FrameCoder.decode(text) {
                if f.type == "screencast_frame" { frames += 1 }
                if f.type == "result", f.id == .int(2) { break }
            }
            return frames
        }
        try await Task.sleep(for: .milliseconds(1500))
        try await hub.send(FrameCoder.encode(.call(id: 2, method: "screencast_stop", params: nil)))
        #expect(await reader.value == 2)
    }
}
#endif
