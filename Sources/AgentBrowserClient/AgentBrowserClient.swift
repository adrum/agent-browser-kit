import AgentBrowserProtocol
import AgentBrowserScripts
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Makes a WKWebView a browser that agents can drive through a hub.
///
/// The embedder owns everything around it: it creates the web view and its
/// configuration (data store, proxy), sets the navigation and UI delegates
/// (certificate trust, new windows), makes the transport, and draws any UI.
/// The client adds its scripts to the configuration, watches the web view's
/// loading state by observation (never taking its delegates), answers the
/// hub's calls, and reports what happens as events.
///
///     let config = WKWebViewConfiguration()
///     client.configure(config)                 // before creating the web view
///     let webView = WKWebView(frame: .zero, configuration: config)
///     client.attach(webView)
///     for await event in client.events() { … } // reviews, page changes, activity
///     try await client.run(WebSocketTransport(hubURL: url, token: token))  // until it disconnects
@MainActor
public final class AgentBrowserClient {
    /// What the client reports. Each call to `events()` gets every event from
    /// then on.
    public enum Event: Sendable {
        case connected(browserID: String)
        case disconnected(String?)
        /// An agent asked the user to look at a page (request_review). The
        /// client has already loaded it; show the note prominently.
        case review(url: URL, note: String, id: String?, agent: String?)
        /// The person's checklist changed (the hub sends it on connect and on
        /// every change), newest first.
        case checklist([ChecklistItem])
        case page(url: String, title: String, loading: Bool)
        /// An agent just called a method ("navigate", "screenshot", …).
        case activity(method: String)
        /// A call started or finished, with the agent that made it when the
        /// hub said (see PROTOCOL.md, Agents).
        case callStarted(method: String, agent: AgentInfo?)
        case callFinished(method: String, agent: AgentInfo?)
        /// The hub's word on what an agent is doing.
        case agentState(AgentInfo, state: AgentState, note: String?)
        case console(level: String, text: String)
        case network(NetworkRequest)
        /// The user picked an element in pick mode (nil when cancelled).
        case picked(selector: String?)
    }

    /// Things only the embedder can do. Every hook has a default.
    public struct Hooks {
        /// Resize the page to width × height CSS pixels if it can, and return
        /// the size actually achieved (a phone can't resize: return its size).
        public var setViewport: @MainActor (Int, Int) -> Viewport
        /// Force prefers-color-scheme: "dark", "light", or "" for the system's.
        public var setColorScheme: @MainActor (String) -> Void
        /// Show the web view (an agent opened a page in it).
        public var show: @MainActor (_ forReview: Bool) -> Void
        /// Tear down a headless browser (the `close` method). nil refuses it,
        /// as a browser the user is looking at should.
        public var close: (@MainActor () -> Void)?

        public init(setViewport: (@MainActor (Int, Int) -> Viewport)? = nil,
                    setColorScheme: (@MainActor (String) -> Void)? = nil,
                    show: (@MainActor (Bool) -> Void)? = nil,
                    close: (@MainActor () -> Void)? = nil) {
            self.setViewport = setViewport ?? { _, _ in Viewport(width: 0, height: 0) }
            self.setColorScheme = setColorScheme ?? { _ in }
            self.show = show ?? { _ in }
            self.close = close
        }
    }

    public var identity: BrowserIdentity
    /// Whether interactions show the agent's cursor (never in a headless
    /// browser, where no one watches), and its color.
    public var showsAgentCursor = true
    /// Which frames' console output and network requests to send to the
    /// hub, by their origin; the browser's own events (`events()`) still get
    /// them all. A browser for development might send only its dev sites',
    /// so what's browsed elsewhere never reaches agents. nil sends every
    /// origin's. They're captured in the page's own JavaScript, so a page can
    /// make them up; frames on another origin than the page's (ads, embeds)
    /// are never reported at all.
    public var reportsFrom: (@MainActor (WKSecurityOrigin) -> Bool)?
    /// Which pages calls from the hub (agents, viewers) may use. nil allows
    /// every page. Otherwise they can't open another page, and can't read,
    /// run code in, capture or act on a tab that's on one; its address and
    /// title are hidden from them too. The browser's own `perform` calls
    /// aren't limited. about:blank is always allowed.
    public var agentsMayUse: (@MainActor (URL) -> Bool)?

    /// Whether agents may use this address (see agentsMayUse).
    public func agentsMayUse(_ url: URL?) -> Bool {
        guard let rule = agentsMayUse else { return true }
        guard let url else { return true }
        if url.absoluteString == "about:blank" { return true }
        return rule(url)
    }

    /// Methods that don't touch the page's content: allowed on any page.
    private static let pageless: Set<BrowserMethod> = [
        .setViewport, .setMedia, .setColorScheme, .setDevice, .tabs, .close, .screencastStop, .blockURLs,
        .history, .newTab, .selectTab, .closeTab,
    ]

    /// Refuses a hub call that would open, or use, a page agents may not.
    private func checkAgentsMayUse(_ method: String, _ params: [String: JSONValue]) throws {
        guard agentsMayUse != nil, let m = BrowserMethod(rawValue: method) else { return }
        if m == .navigate || m == .review || m == .newTab, let target = params["url"]?.string, !target.isEmpty {
            guard agentsMayUse(URL(string: target)) else {
                throw Failure("this browser doesn't let agents open \(URL(string: target)?.host ?? target); the person using it can allow sites in its settings")
            }
            return
        }
        guard !Self.pageless.contains(m) else { return }
        guard agentsMayUse(webView?.url) else {
            throw Failure("this tab is on a site this browser doesn't let agents use; navigate to a dev site, or ask the person to allow it in the browser's settings")
        }
    }
    public var agentCursorColor = "#0A84FF"
    /// Settable any time, so hooks that need the web view can be set after
    /// it exists.
    public var hooks: Hooks
    public private(set) var webView: WKWebView?
    public private(set) var browserID: String?

    private var transport: (any AgentBrowserTransport)?
    private var continuations: [UUID: AsyncStream<Event>.Continuation] = [:]
    private var observations: [NSKeyValueObservation] = []
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    private var blockList: WKContentRuleList?
    private var screencast: Task<Void, Never>?
    private var screencastUnacked: Set<Int> = []
    private var nextFrame = 0
    private let bridge = ScriptBridge()

    public init(identity: BrowserIdentity, hooks: Hooks = Hooks()) {
        self.identity = identity
        self.hooks = hooks
        bridge.client = self
    }

    // MARK: Setup

    /// Adds the page scripts and their message handlers to a configuration.
    /// Call it before creating the web view from that configuration.
    public func configure(_ config: WKWebViewConfiguration) {
        let ucc = config.userContentController
        // Console and network capture wrap the page's own console, fetch and
        // XMLHttpRequest, so they run in the page's JavaScript; what they
        // report is the page's word (see reportsFrom).
        ucc.addUserScript(WKUserScript(source: AgentBrowserScripts.console, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: AgentBrowserScripts.network, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        for name in [AgentBrowserScripts.Handler.console, AgentBrowserScripts.Handler.network] {
            ucc.add(bridge, name: name)
        }
        // Everything else runs in a world of its own, out of the page's
        // reach: vitals, picking, and every helper agents read and act
        // through (see run).
        ucc.addUserScript(WKUserScript(source: AgentBrowserScripts.vitals, injectionTime: .atDocumentStart,
                                       forMainFrameOnly: true, in: Self.world))
        ucc.add(bridge, contentWorld: Self.world, name: AgentBrowserScripts.Handler.pick)
    }

    /// The JavaScript world the helpers run in: they share the page's DOM,
    /// but not its globals or prototypes, so a page can't change what they
    /// see or do (redefine querySelector, innerText, dispatchEvent) or post
    /// as them. Only `evaluate` runs in the page's own world, as asked.
    public static let world = WKContentWorld.world(name: "agent-browser-kit")

    /// Starts following a web view made from a configured configuration.
    public func attach(_ webView: WKWebView) {
        self.webView = webView
        let changed: @Sendable (WKWebView) -> Void = { [weak self] _ in
            Task { @MainActor in self?.pageChanged() }
        }
        observations = [
            webView.observe(\.url) { v, _ in changed(v) },
            webView.observe(\.title) { v, _ in changed(v) },
            webView.observe(\.isLoading) { v, _ in changed(v) },
        ]
    }

    /// A new stream of events. Finishes when the client is deallocated.
    public func events() -> AsyncStream<Event> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.continuations[id] = nil }
            }
        }
    }

    private func emit(_ event: Event) {
        for c in continuations.values { c.yield(event) }
    }

    // MARK: Connection

    /// Connects through a transport and answers the hub until the
    /// connection ends; then returns (or throws its error). Call it again
    /// with a new transport to reconnect; the hub delivers any reviews that
    /// queued up meanwhile.
    public func run(_ transport: any AgentBrowserTransport) async throws {
        self.transport = transport
        defer {
            self.transport = nil
            browserID = nil
            stopScreencast()
        }
        do {
            var hello = identity
            if let v = webView?.bounds.size, v.width > 0 { hello.viewport = Viewport(width: Int(v.width), height: Int(v.height)) }
            try await send(.hello(hello))
            while true {
                let frame = try FrameCoder.decode(try await transport.receive())
                handle(frame)
            }
        } catch {
            emit(.disconnected(error.localizedDescription))
            await transport.close()
            throw error
        }
    }

    /// Ends the current connection, if any.
    public func disconnect() async {
        await transport?.close()
    }

    private func send(_ frame: Frame) async throws {
        guard let transport else { throw TransportError.closed }
        try await transport.send(try FrameCoder.encode(frame))
    }

    /// Checks an item off the person's checklist: the hub tells the agent.
    public func reviewDone(id: String, verdict: ChecklistItem.Verdict, comment: String? = nil) async throws {
        try await send(.reviewDone(id: id, state: verdict, note: comment))
    }

    private func sendQuietly(_ frame: Frame) {
        Task { try? await send(frame) }
    }

    private func handle(_ frame: Frame) {
        switch frame.type {
        case "welcome":
            if case .string(let id) = frame.id {
                browserID = id
                emit(.connected(browserID: id))
            }
            pageChanged()
        case "screencast_ack":
            if let n = frame.frameId { screencastUnacked.remove(n) }
        case "checklist":
            emit(.checklist(frame.items ?? []))
        case "call":
            guard let id = frame.id else { return }
            let method = frame.method ?? ""
            let params = frame.params?.object ?? [:]
            let agent = frame.agent
            emit(.activity(method: method))
            emit(.callStarted(method: method, agent: agent))
            Task {
                do {
                    try checkAgentsMayUse(method, params)
                    let result = try await perform(method, params)
                    try? await send(.result(id: id, result: result))
                } catch {
                    try? await send(.failure(id: id, error: error.localizedDescription))
                }
                emit(.callFinished(method: method, agent: agent))
            }
        case "agent":
            if let agent = frame.agent, let state = frame.state.flatMap(AgentState.init(rawValue:)) {
                emit(.agentState(agent, state: state, note: frame.note))
            }
        default:
            break
        }
    }

    private func pageChanged() {
        guard let webView else { return }
        let url = webView.url?.absoluteString ?? "", title = webView.title ?? ""
        emit(.page(url: url, title: title, loading: webView.isLoading))
        // A page agents may not use: they learn it's loading, not where.
        let shown = agentsMayUse(webView.url)
        sendQuietly(.page(url: shown ? url : "", title: shown ? title : "", loading: webView.isLoading))
        if !webView.isLoading {
            let waiters = loadWaiters
            loadWaiters = []
            waiters.forEach { $0.resume() }
        }
    }

    fileprivate func pageReported(_ name: String, _ body: [String: Any], toHub: Bool) {
        switch name {
        case AgentBrowserScripts.Handler.network:
            guard let data = try? JSONSerialization.data(withJSONObject: body),
                  let request = try? JSONDecoder().decode(NetworkRequest.self, from: data) else { return }
            emit(.network(request))
            if toHub { sendQuietly(.network(request)) }
        case AgentBrowserScripts.Handler.pick:
            emit(.picked(selector: (body["selector"] as? String).flatMap { $0.isEmpty ? nil : $0 }))
        default:
            let level = body["level"] as? String ?? "log", text = body["text"] as? String ?? ""
            emit(.console(level: level, text: text))
            if toHub { sendQuietly(.console(level: level, text: text)) }
        }
    }

    // MARK: Methods

    public struct Failure: LocalizedError, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// Answers one method (see BrowserMethod). Public so an embedder can run
    /// the same operations from its own UI.
    public func perform(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        guard let webView else { throw Failure("no web view is attached") }
        func str(_ k: String) -> String { params[k]?.string ?? "" }
        switch BrowserMethod(rawValue: method) {
        case .navigate:
            guard let url = URL(string: str("url")), url.scheme != nil else {
                throw Failure("navigate needs a full URL, like https://example.test/")
            }
            hooks.show(false)
            try await load(url)
            return pageInfo(webView)
        case .pageInfo:
            return pageInfo(webView)
        case .pageContent:
            let text = try await webView.callAsyncJavaScript("return document.body ? document.body.innerText : ''",
                                                              arguments: [:], in: nil, contentWorld: Self.world) as? String
            return .object(["url": .string(webView.url?.absoluteString ?? ""), "title": .string(webView.title ?? ""),
                            "text": .string(text ?? "")])
        case .evaluate:
            let value: Any?
            do {
                value = try await webView.callAsyncJavaScript(str("script"), arguments: [:], contentWorld: .page)
            } catch {
                throw Self.scriptFailure(error)
            }
            return .object(["value": JSONValue(any: value)])
        case .screenshot:
            return .object(["png": .string(try await screenshot(fullPage: params["fullPage"]?.bool ?? false))])
        case .interactions:
            let actions = try JSONEncoder().encode(params["actions"] ?? .array([]))
            return .object(["results": try await run(AgentBrowserScripts.interactions, [
                "actions": String(decoding: actions, as: UTF8.self),
                "showCursor": showsAgentCursor && !identity.headless, "cursorColor": agentCursorColor,
            ])])
        case .elements:
            return try await run(AgentBrowserScripts.elements, ["selector": str("selector"), "limit": params["limit"]?.int ?? 200])
        case .waitFor:
            let timeout = min(max(params["timeout"]?.int ?? 10_000, 100), 60_000)
            return try await run(AgentBrowserScripts.waitFor, [
                "selector": str("selector"), "text": str("text"), "gone": params["gone"]?.bool ?? false,
                "visible": params["visible"]?.bool ?? true, "timeout": timeout,
            ])
        case .history:
            switch str("action") {
            case "back":
                guard webView.canGoBack else { throw Failure("there's no earlier page") }
                webView.goBack()
            case "forward":
                guard webView.canGoForward else { throw Failure("there's no later page") }
                webView.goForward()
            case "reload": webView.reload()
            default: throw Failure("history's action is back, forward or reload")
            }
            await waitForLoad()
            return pageInfo(webView)
        case .setViewport:
            let v = hooks.setViewport(params["width"]?.int ?? 0, params["height"]?.int ?? 0)
            sendQuietly(.viewport(v))
            return .object(["width": .number(Double(v.width)), "height": .number(Double(v.height))])
        case .setMedia:
            let media = str("media")
            webView.mediaType = media.isEmpty ? nil : media
            return .object([:])
        case .setColorScheme:
            hooks.setColorScheme(str("scheme"))
            return .object(["scheme": .string(str("scheme").isEmpty ? "system" : str("scheme"))])
        case .setDevice:
            // A preset by name, or explicit width/height/userAgent. Only the
            // user agent is the client's; sizing is the embedder's (a phone
            // keeps its own size and reports it).
            let device: DevicePreset
            if let id = params["preset"]?.string {
                guard let p = DevicePreset.named(id) else {
                    throw Failure("no device \(id); use one of \(DevicePreset.all.map(\.id).joined(separator: ", "))")
                }
                device = p
            } else {
                device = DevicePreset(id: "custom", name: "Custom", width: params["width"]?.int ?? 0,
                                      height: params["height"]?.int ?? 0, userAgent: params["userAgent"]?.string)
            }
            let uaChanged = webView.customUserAgent != device.userAgent
            webView.customUserAgent = device.userAgent
            let v = hooks.setViewport(device.width, device.height)
            sendQuietly(.viewport(v))
            if uaChanged, webView.url != nil { webView.reload() }
            return .object(["device": .string(device.id), "width": .number(Double(v.width)),
                            "height": .number(Double(v.height)), "userAgent": .string(device.userAgent ?? "default")])
        case .close:
            guard identity.headless, let close = hooks.close else {
                throw Failure("only a headless browser can be closed; this one is someone's")
            }
            // After the answer goes out.
            Task { try? await Task.sleep(for: .milliseconds(200)); close() }
            return .object([:])
        case .review:
            guard !identity.headless else { throw Failure("a headless browser can't show a review; nobody sees it") }
            guard let url = URL(string: str("url")) else { throw Failure("review needs a URL") }
            hooks.show(true)
            emit(.review(url: url, note: str("note"), id: params["id"]?.string, agent: params["agent"]?.string))
            webView.load(URLRequest(url: url))
            return .object([:])
        case .dom:
            return try await run(AgentBrowserScripts.domTree, ["selector": str("selector"), "depth": params["depth"]?.int ?? 3])
        case .element:
            guard !str("selector").isEmpty else { throw Failure("element needs a selector") }
            let props = params["properties"]?.array?.compactMap(\.string) ?? []
            return try await run(AgentBrowserScripts.element, ["selector": str("selector"), "properties": props])
        case .highlight:
            return try await run(AgentBrowserScripts.highlight, ["selector": str("selector")])
        case .storage:
            return try await storage()
        case .setCookie:
            try await setCookie(params)
            return .object([:])
        case .deleteCookie:
            let name = str("name"), domain = str("domain")
            let n = await deleteCookies { $0.name == name && (domain.isEmpty || $0.domain == domain) }
            return .object(["deleted": .number(Double(n))])
        case .editStorage:
            return try await run(AgentBrowserScripts.editStorage, [
                "area": params["area"]?.string ?? "local", "action": str("action"), "key": str("key"), "value": str("value"),
            ])
        case .clearSiteData:
            return .object(["cleared": .number(Double(await clearSiteData()))])
        case .performance:
            return try await run(AgentBrowserScripts.performance, [:])
        case .blockURLs:
            let patterns = params["patterns"]?.array?.compactMap(\.string).filter { !$0.isEmpty } ?? []
            try await setBlocked(patterns)
            return .object(["blocking": .array(patterns.map(JSONValue.string))])
        case .screencastStart:
            startScreencast(ScreencastOptions(params: params))
            return .object([:])
        case .screencastStop:
            stopScreencast()
            return .object([:])
        case .dispatchInput:
            let events = try JSONEncoder().encode(params["events"] ?? .array([]))
            let n = try await run(AgentBrowserScripts.dispatchInput, ["events": String(decoding: events, as: UTF8.self)])
            return .object(["dispatched": .number(n.double ?? 0)])
        case .tabs:
            // One web view: one tab. An embedder with tabs answers these itself.
            let tab = TabInfo(id: "main", url: webView.url?.absoluteString ?? "", title: webView.title ?? "",
                              loading: webView.isLoading, active: true)
            return .object(["tabs": .array([Self.json(tab)])])
        case .newTab, .selectTab, .closeTab:
            throw Failure("this browser has one tab")
        case nil:
            throw Failure("this browser doesn't support \(method)")
        }
    }

    private static func json<T: Encodable>(_ value: T) -> JSONValue {
        guard let data = try? JSONEncoder().encode(value) else { return .null }
        return (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
    }

    private func pageInfo(_ webView: WKWebView) -> JSONValue {
        .object([
            "url": .string(webView.url?.absoluteString ?? ""), "title": .string(webView.title ?? ""),
            "loading": .bool(webView.isLoading),
            "viewport": .object(["width": .number(Double(webView.bounds.width)), "height": .number(Double(webView.bounds.height))]),
        ])
    }

    /// Runs a function-body script with named arguments, in the helpers'
    /// own world (see `world`).
    public func run(_ script: String, _ args: [String: Any]) async throws -> JSONValue {
        guard let webView else { throw Failure("no web view is attached") }
        do {
            return JSONValue(any: try await webView.callAsyncJavaScript(script, arguments: args, in: nil, contentWorld: Self.world))
        } catch {
            throw Self.scriptFailure(error)
        }
    }

    /// The script's own message ("timed out after 10000 ms waiting for…"),
    /// not WebKit's "A JavaScript exception occurred".
    static func scriptFailure(_ error: Error) -> Error {
        let info = (error as NSError).userInfo
        if let message = info["WKJavaScriptExceptionMessage"] as? String, !message.isEmpty {
            return Failure(message.hasPrefix("Error: ") ? String(message.dropFirst(7)) : message)
        }
        return error
    }

    /// Starts pick mode in the page; the choice arrives as `.picked`.
    public func startPick() async {
        _ = try? await run(AgentBrowserScripts.pick, [:])
    }

    // MARK: Loading

    private func load(_ url: URL) async throws {
        webView?.load(URLRequest(url: url))
        await waitForLoad()
    }

    /// Waits for the current load to finish (at most a minute).
    private func waitForLoad() async {
        try? await Task.sleep(for: .milliseconds(50)) // let the load start
        guard let webView, webView.isLoading else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            loadWaiters.append(c)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                let waiters = self.loadWaiters
                self.loadWaiters = []
                waiters.forEach { $0.resume() }
            }
        }
    }

    // MARK: Screenshots

    /// The visible page, or with fullPage the whole page (rendered through a
    /// PDF of it, which works the same on every platform), as base64 PNG.
    private func screenshot(fullPage: Bool) async throws -> String {
        guard let webView else { throw Failure("no web view is attached") }
        // Agents shouldn't see their own cursor in what they capture.
        _ = try? await webView.evaluateJavaScript(
            "document.querySelectorAll('[data-agent-cursor]').forEach(e => e.style.visibility = 'hidden'); 0",
            in: nil, contentWorld: Self.world)
        defer {
            webView.evaluateJavaScript(
                "document.querySelectorAll('[data-agent-cursor]').forEach(e => e.style.visibility = ''); 0",
                in: nil, in: Self.world, completionHandler: nil)
        }
        if fullPage {
            let pdf = try await webView.pdf(configuration: WKPDFConfiguration())
            guard let png = Self.rasterize(pdf: pdf) else { throw Failure("couldn't render the full page") }
            return png.base64EncodedString()
        }
        let image = try await webView.takeSnapshot(configuration: WKSnapshotConfiguration())
        guard let png = Self.pngData(image) else { throw Failure("couldn't encode the screenshot") }
        return png.base64EncodedString()
    }

    private static func rasterize(pdf: Data, scale: CGFloat = 2) -> Data? {
        guard let provider = CGDataProvider(data: pdf as CFData), let doc = CGPDFDocument(provider),
              let page = doc.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        let width = Int(box.width * scale), height = Int(box.height * scale)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        ctx.drawPDFPage(page)
        guard let cg = ctx.makeImage() else { return nil }
        return png(cg)
    }

    private static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    #if canImport(AppKit) && !targetEnvironment(macCatalyst)
    private static func pngData(_ image: NSImage) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return png(cg)
    }
    #else
    private static func pngData(_ image: UIImage) -> Data? { image.pngData() }
    #endif

    // MARK: Screencast

    /// WebKit has no paint callback, so the screencast samples the view
    /// about 30 times a second (fewer with everyNthFrame), sends a frame only
    /// when the image changed (or a second has passed, so new viewers get
    /// one), and pauses while two frames are unacknowledged.
    private func startScreencast(_ options: ScreencastOptions) {
        screencast?.cancel()
        screencastUnacked = []
        screencast = Task { [weak self] in await self?.runScreencast(options) }
    }

    private func stopScreencast() {
        screencast?.cancel()
        screencast = nil
        screencastUnacked = []
    }

    private func runScreencast(_ options: ScreencastOptions) async {
        let interval = Duration.milliseconds(33 * max(1, options.everyNthFrame ?? 1))
        let quality = Double(min(max(options.quality ?? 60, 1), 100)) / 100
        let clock = ContinuousClock()
        var last: Data?
        var lastSent = clock.now - .seconds(10)
        while !Task.isCancelled {
            let started = clock.now
            // No frames of a page agents may not use.
            if screencastUnacked.count < 2, let webView, webView.bounds.width > 0, webView.bounds.height > 0,
               agentsMayUse(webView.url),
               let (jpeg, metadata) = try? await captureFrame(webView, options, quality),
               jpeg != last || started - lastSent >= .seconds(1), !Task.isCancelled {
                nextFrame += 1
                screencastUnacked.insert(nextFrame)
                try? await send(.screencastFrame(frameId: nextFrame, data: jpeg.base64EncodedString(), metadata: metadata))
                last = jpeg
                lastSent = started
            }
            try? await Task.sleep(until: started + interval, clock: clock)
        }
    }

    private func captureFrame(_ webView: WKWebView, _ options: ScreencastOptions,
                              _ quality: Double) async throws -> (Data, ScreencastMetadata) {
        let size = webView.bounds.size
        let scale = Self.displayScale(webView)
        var width = size.width
        if let w = options.maxWidth, w > 0 { width = min(width, CGFloat(w) / scale) }
        if let h = options.maxHeight, h > 0 { width = min(width, CGFloat(h) / scale * size.width / size.height) }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(width))
        config.afterScreenUpdates = false
        let image = try await webView.takeSnapshot(configuration: config)
        guard let cg = Self.cgImage(image), let jpeg = Self.jpeg(cg, quality: quality) else {
            throw Failure("couldn't encode a screencast frame")
        }
        let scroll = (try? await webView.evaluateJavaScript("[scrollX, scrollY]", in: nil, contentWorld: Self.world)
            as? [NSNumber])?.map(\.doubleValue) ?? []
        let metadata = ScreencastMetadata(width: Int(size.width), height: Int(size.height), deviceScaleFactor: Double(scale),
                                          scrollX: scroll.first ?? 0, scrollY: scroll.last ?? 0)
        return (jpeg, metadata)
    }

    private static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    #if canImport(AppKit) && !targetEnvironment(macCatalyst)
    private static func cgImage(_ image: NSImage) -> CGImage? { image.cgImage(forProposedRect: nil, context: nil, hints: nil) }
    private static func displayScale(_ view: WKWebView) -> CGFloat { view.window?.backingScaleFactor ?? 2 }
    #else
    private static func cgImage(_ image: UIImage) -> CGImage? { image.cgImage }
    private static func displayScale(_ view: WKWebView) -> CGFloat { view.traitCollection.displayScale }
    #endif

    // MARK: Storage

    private var cookieStore: WKHTTPCookieStore? { webView?.configuration.websiteDataStore.httpCookieStore }

    /// The cookies the current page's host would send or receive.
    public func cookiesForPage() async -> [HTTPCookie] {
        guard let store = cookieStore else { return [] }
        let host = webView?.url?.host?.lowercased() ?? ""
        let all = await store.allCookies()
        guard !host.isEmpty else { return all }
        return all.filter {
            let d = $0.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return host == d || host.hasSuffix("." + d)
        }
    }

    private func storage() async throws -> JSONValue {
        var out = try await run(AgentBrowserScripts.webStorage, [:]).object ?? [:]
        out["cookies"] = .array(await cookiesForPage().map(Self.cookieJSON))
        return .object(out)
    }

    public static func cookieJSON(_ c: HTTPCookie) -> JSONValue {
        var d: [String: JSONValue] = [
            "name": .string(c.name), "value": .string(c.value), "domain": .string(c.domain), "path": .string(c.path),
            "secure": .bool(c.isSecure), "httpOnly": .bool(c.isHTTPOnly), "session": .bool(c.isSessionOnly),
        ]
        if let e = c.expiresDate { d["expires"] = .string(ISO8601DateFormatter().string(from: e)) }
        if let s = c.sameSitePolicy { d["sameSite"] = .string(s.rawValue) }
        return .object(d)
    }

    private func setCookie(_ p: [String: JSONValue]) async throws {
        guard let name = p["name"]?.string, !name.isEmpty else { throw Failure("set_cookie needs a name") }
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: p["value"]?.string ?? "",
            .domain: (p["domain"]?.string).flatMap { $0.isEmpty ? nil : $0 } ?? (webView?.url?.host ?? ""),
            .path: (p["path"]?.string).flatMap { $0.isEmpty ? nil : $0 } ?? "/",
        ]
        if p["secure"]?.bool == true { props[.secure] = "TRUE" }
        if p["httpOnly"]?.bool == true { props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if let s = p["sameSite"]?.string, !s.isEmpty { props[.sameSitePolicy] = s }
        if let secs = p["expires"]?.double { props[.expires] = Date(timeIntervalSince1970: secs) }
        guard let cookie = HTTPCookie(properties: props), let store = cookieStore else {
            throw Failure("that cookie isn't valid (it needs a name and a domain)")
        }
        // Only a cookie the current page's site would get, like the ones
        // storage lists and delete_cookie removes.
        let host = webView?.url?.host?.lowercased() ?? ""
        let d = cookie.domain.lowercased(), bare = d.hasPrefix(".") ? String(d.dropFirst()) : d
        // Never a bare TLD (".test"): every site on it would get the cookie.
        guard !host.isEmpty, bare.contains(".") || bare == host,
              host == bare || (d.hasPrefix(".") && host.hasSuffix("." + bare)) else {
            throw Failure("set_cookie only sets cookies for the current page's site (\(host.isEmpty ? "none" : host))")
        }
        await store.setCookie(cookie)
    }

    /// Deletes the page's cookies that match; returns how many.
    @discardableResult
    public func deleteCookies(where match: (HTTPCookie) -> Bool) async -> Int {
        guard let store = cookieStore else { return 0 }
        let doomed = await cookiesForPage().filter(match)
        for c in doomed { await store.deleteCookie(c) }
        return doomed.count
    }

    /// Removes everything stored for the current site.
    public func clearSiteData() async -> Int {
        guard let webView, let host = webView.url?.host?.lowercased() else { return 0 }
        let store = webView.configuration.websiteDataStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types).filter {
            let name = $0.displayName.lowercased()
            return host == name || host.hasSuffix("." + name)
        }
        await store.removeData(ofTypes: types, for: records)
        _ = try? await run("try { localStorage.clear(); sessionStorage.clear(); } catch {}", [:])
        return records.count
    }

    // MARK: Blocking

    /// Blocks requests whose URL contains any pattern (* matches anything)
    /// with a content rule list, so every kind of request is stopped.
    public func setBlocked(_ patterns: [String]) async throws {
        guard let ucc = webView?.configuration.userContentController else { return }
        if let blockList { ucc.remove(blockList) }
        blockList = nil
        guard !patterns.isEmpty else { return }
        let rules = patterns.map { p -> [String: Any] in
            let regex = NSRegularExpression.escapedPattern(for: p).replacingOccurrences(of: "\\*", with: ".*")
            return ["trigger": ["url-filter": regex], "action": ["type": "block"]]
        }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: rules), as: UTF8.self)
        guard let list = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "agent-browser-block", encodedContentRuleList: json) else { return }
        ucc.add(list)
        blockList = list
    }
}

/// Receives what the page scripts post; held weakly so the configuration
/// doesn't keep the client alive.
@MainActor
private final class ScriptBridge: NSObject, WKScriptMessageHandler {
    weak var client: AgentBrowserClient?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        let frame = message.frameInfo
        MainActor.assumeIsolated {
            guard let client else { return }
            // Picks come from the helpers' world, which pages can't reach;
            // console and network reports from the page, and only from its
            // own origin's frames, where the embedder wants them.
            var toHub = true
            if message.name != AgentBrowserScripts.Handler.pick {
                guard frame.isMainFrame || Self.sameOrigin(frame.securityOrigin, client.webView?.url) else { return }
                toHub = client.reportsFrom?(frame.securityOrigin) ?? true
            }
            client.pageReported(message.name, body, toHub: toHub)
        }
    }

    private static func sameOrigin(_ origin: WKSecurityOrigin, _ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        let defaultPort = scheme == "https" ? 443 : scheme == "http" ? 80 : 0
        let port = url.port ?? defaultPort
        let originPort = origin.port == 0 ? defaultPort : origin.port
        return origin.protocol.lowercased() == scheme && origin.host.lowercased() == host && originPort == port
    }
}
