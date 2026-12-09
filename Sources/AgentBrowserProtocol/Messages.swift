import Foundation

/// The wire protocol between a browser and a hub: one JSON object per
/// websocket text frame. See PROTOCOL.md for the full description.
public enum AgentBrowserProtocolVersion {
    /// Bumped on incompatible changes. Sent in `hello`.
    public static let current = 1
}

/// What a browser is, as it tells the hub when it connects.
public struct BrowserIdentity: Codable, Sendable, Equatable {
    /// A stable, user-meaningful name ("Austin's iPhone"). Queued review
    /// requests are matched to a reconnecting browser by this name, so keep
    /// it the same across launches.
    public var name: String
    /// "mac", "iphone", "ipad", "vision" or "other".
    public var device: String
    public var platform: String?
    public var model: String?
    /// True for a browser not on the hub's own machine.
    public var remote: Bool
    /// True for a browser no one sees, opened for an agent's own use. Hubs
    /// use it only by name and never send it a review.
    public var headless: Bool
    /// The rendering engine: "webkit" (nil means webkit), "chromium",
    /// "webview2", …
    public var engine: String?
    /// The browser can open headless WebKit browsers for agents when the hub
    /// calls `open_headless` (see PROTOCOL.md, Hosting headless browsers).
    public var hostsHeadless: Bool
    /// Whether the browser has tabs (see PROTOCOL.md, Tabs).
    public var tabs: Bool
    public var clientVersion: String?
    /// Which app the browser is ("acme-browser", "acme-ide", …), so a hub
    /// can tell apps apart and prefer one.
    public var app: String?
    public var viewport: Viewport

    public init(name: String, device: String, platform: String? = nil, model: String? = nil,
                remote: Bool = false, headless: Bool = false, engine: String? = nil, tabs: Bool = false,
                clientVersion: String? = nil, app: String? = nil, hostsHeadless: Bool = false, viewport: Viewport) {
        self.name = name
        self.device = device
        self.platform = platform
        self.model = model
        self.remote = remote
        self.headless = headless
        self.engine = engine
        self.hostsHeadless = hostsHeadless
        self.tabs = tabs
        self.clientVersion = clientVersion
        self.app = app
        self.viewport = viewport
    }

    // Fields added after 0.1 decode as absent when missing.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        device = try c.decode(String.self, forKey: .device)
        platform = try c.decodeIfPresent(String.self, forKey: .platform)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        remote = try c.decodeIfPresent(Bool.self, forKey: .remote) ?? false
        headless = try c.decodeIfPresent(Bool.self, forKey: .headless) ?? false
        engine = try c.decodeIfPresent(String.self, forKey: .engine)
        hostsHeadless = try c.decodeIfPresent(Bool.self, forKey: .hostsHeadless) ?? false
        tabs = try c.decodeIfPresent(Bool.self, forKey: .tabs) ?? false
        clientVersion = try c.decodeIfPresent(String.self, forKey: .clientVersion)
        app = try c.decodeIfPresent(String.self, forKey: .app)
        viewport = try c.decode(Viewport.self, forKey: .viewport)
    }
}

/// A content size in CSS pixels.
public struct Viewport: Codable, Sendable, Equatable {
    public var width: Int
    public var height: Int
    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// One request a page made. Sent when it starts and again (same id) when it
/// finishes; the later one replaces the earlier.
public struct NetworkRequest: Codable, Sendable, Equatable {
    public var id: String
    public var url: String
    public var method: String?
    /// fetch, xhr, document, script, css, img, …
    public var type: String?
    public var status: Int?
    public var started: Double?
    public var duration: Double?
    public var size: Int?
    public var error: String?
    public var done: Bool?
    public var requestHeaders: [String: String]?
    public var responseHeaders: [String: String]?
    public var requestBody: String?
    public var responseBody: String?
    public var page: String?
    // Resource Timing loads only (ids starting "r"): Unix milliseconds (0 when
    // unknown), body sizes, the Content-Type and the protocol (h2, http/1.1).
    public var startedAt: Double?
    public var responseStart: Double?
    public var responseEnd: Double?
    public var encoded: Int?
    public var decoded: Int?
    public var contentType: String?
    public var `protocol`: String?

    public init(id: String, url: String, method: String? = nil, type: String? = nil, status: Int? = nil,
                started: Double? = nil, duration: Double? = nil, size: Int? = nil, error: String? = nil,
                done: Bool? = nil, requestHeaders: [String: String]? = nil, responseHeaders: [String: String]? = nil,
                requestBody: String? = nil, responseBody: String? = nil, page: String? = nil,
                startedAt: Double? = nil, responseStart: Double? = nil, responseEnd: Double? = nil,
                encoded: Int? = nil, decoded: Int? = nil, contentType: String? = nil, protocol: String? = nil) {
        self.id = id; self.url = url; self.method = method; self.type = type; self.status = status
        self.started = started; self.duration = duration; self.size = size; self.error = error; self.done = done
        self.requestHeaders = requestHeaders; self.responseHeaders = responseHeaders
        self.requestBody = requestBody; self.responseBody = responseBody; self.page = page
        self.startedAt = startedAt; self.responseStart = responseStart; self.responseEnd = responseEnd
        self.encoded = encoded; self.decoded = decoded; self.contentType = contentType; self.protocol = `protocol`
    }

    /// Without headers and bodies, for listing.
    public var summary: NetworkRequest {
        var r = self
        r.requestHeaders = nil; r.responseHeaders = nil; r.requestBody = nil; r.responseBody = nil
        return r
    }
}

/// Every frame, either direction. Fields not used by a frame's type are nil.
public struct Frame: Codable, Sendable {
    public var type: String
    // call / result
    public var id: CallID?
    public var method: String?
    public var params: JSONValue?
    public var result: JSONValue?
    public var error: String?
    // hello (identity fields are flattened, as on the wire)
    public var protocolVersion: Int?
    public var name: String?
    public var device: String?
    public var platform: String?
    public var model: String?
    public var remote: Bool?
    public var headless: Bool?
    public var engine: String?
    /// hello: the browser can host headless browsers.
    public var hostsHeadless: Bool?
    /// hello: the browser has tabs. tabs event: the tabs.
    public var hasTabs: Bool?
    public var clientVersion: String?
    /// hello: the app (see BrowserIdentity.app).
    public var app: String?
    public var viewport: Viewport?
    // page
    public var url: String?
    public var title: String?
    public var loading: Bool?
    // console
    public var level: String?
    public var text: String?
    // viewport
    public var width: Int?
    public var height: Int?
    // network
    public var request: NetworkRequest?
    // screencast_frame / screencast_ack
    public var frameId: Int?
    public var data: String?
    public var metadata: ScreencastMetadata?
    // viewer frames: the browser a request is for, or an event came from
    public var browser: String?
    public var browsers: [BrowserSummary]?
    public var screencast: ScreencastOptions?
    // agents
    public var agent: AgentInfo?
    public var state: String?
    public var note: String?
    // tabs
    public var tabList: [TabInfo]?
    public var opened: TabOpened?
    /// The tab an event is from (nil: the active tab).
    public var tab: String?
    // checklist: the person's checklist, from the hub
    public var items: [ChecklistItem]?

    enum CodingKeys: String, CodingKey {
        case type, id, method, params, result, error, protocolVersion, name, device, platform, model, remote, headless
        case engine, hostsHeadless, clientVersion, app, viewport, url, title, loading, level, text, width, height, request
        case frameId, data, metadata, browser, browsers, screencast, opened, tab, agent, state, note, items
        case tabsField = "tabs"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        id = try c.decodeIfPresent(CallID.self, forKey: .id)
        method = try c.decodeIfPresent(String.self, forKey: .method)
        params = try c.decodeIfPresent(JSONValue.self, forKey: .params)
        result = try c.decodeIfPresent(JSONValue.self, forKey: .result)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        device = try c.decodeIfPresent(String.self, forKey: .device)
        platform = try c.decodeIfPresent(String.self, forKey: .platform)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        remote = try c.decodeIfPresent(Bool.self, forKey: .remote)
        headless = try c.decodeIfPresent(Bool.self, forKey: .headless)
        engine = try c.decodeIfPresent(String.self, forKey: .engine)
        hostsHeadless = try c.decodeIfPresent(Bool.self, forKey: .hostsHeadless)
        clientVersion = try c.decodeIfPresent(String.self, forKey: .clientVersion)
        app = try c.decodeIfPresent(String.self, forKey: .app)
        viewport = try c.decodeIfPresent(Viewport.self, forKey: .viewport)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        loading = try c.decodeIfPresent(Bool.self, forKey: .loading)
        level = try c.decodeIfPresent(String.self, forKey: .level)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        request = try c.decodeIfPresent(NetworkRequest.self, forKey: .request)
        frameId = try c.decodeIfPresent(Int.self, forKey: .frameId)
        data = try c.decodeIfPresent(String.self, forKey: .data)
        metadata = try c.decodeIfPresent(ScreencastMetadata.self, forKey: .metadata)
        browser = try c.decodeIfPresent(String.self, forKey: .browser)
        browsers = try c.decodeIfPresent([BrowserSummary].self, forKey: .browsers)
        screencast = try c.decodeIfPresent(ScreencastOptions.self, forKey: .screencast)
        opened = try c.decodeIfPresent(TabOpened.self, forKey: .opened)
        tab = try c.decodeIfPresent(String.self, forKey: .tab)
        agent = try c.decodeIfPresent(AgentInfo.self, forKey: .agent)
        state = try c.decodeIfPresent(String.self, forKey: .state)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        items = try? c.decodeIfPresent([ChecklistItem].self, forKey: .items)
        // "tabs" is a flag in hello and a list in a tabs event.
        if type == "hello" { hasTabs = try c.decodeIfPresent(Bool.self, forKey: .tabsField) }
        else { tabList = try? c.decodeIfPresent([TabInfo].self, forKey: .tabsField) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(method, forKey: .method)
        try c.encodeIfPresent(params, forKey: .params)
        try c.encodeIfPresent(result, forKey: .result)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(protocolVersion, forKey: .protocolVersion)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(device, forKey: .device)
        try c.encodeIfPresent(platform, forKey: .platform)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encodeIfPresent(remote, forKey: .remote)
        try c.encodeIfPresent(headless, forKey: .headless)
        try c.encodeIfPresent(engine, forKey: .engine)
        try c.encodeIfPresent(hostsHeadless, forKey: .hostsHeadless)
        try c.encodeIfPresent(clientVersion, forKey: .clientVersion)
        try c.encodeIfPresent(app, forKey: .app)
        try c.encodeIfPresent(viewport, forKey: .viewport)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(loading, forKey: .loading)
        try c.encodeIfPresent(level, forKey: .level)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(width, forKey: .width)
        try c.encodeIfPresent(height, forKey: .height)
        try c.encodeIfPresent(request, forKey: .request)
        try c.encodeIfPresent(frameId, forKey: .frameId)
        try c.encodeIfPresent(data, forKey: .data)
        try c.encodeIfPresent(metadata, forKey: .metadata)
        try c.encodeIfPresent(browser, forKey: .browser)
        try c.encodeIfPresent(browsers, forKey: .browsers)
        try c.encodeIfPresent(screencast, forKey: .screencast)
        try c.encodeIfPresent(opened, forKey: .opened)
        try c.encodeIfPresent(tab, forKey: .tab)
        try c.encodeIfPresent(agent, forKey: .agent)
        try c.encodeIfPresent(state, forKey: .state)
        try c.encodeIfPresent(note, forKey: .note)
        try c.encodeIfPresent(items, forKey: .items)
        if type == "hello" { try c.encodeIfPresent(hasTabs, forKey: .tabsField) }
        else { try c.encodeIfPresent(tabList, forKey: .tabsField) }
    }

    public init(type: String) { self.type = type }

    public static func hello(_ identity: BrowserIdentity) -> Frame {
        var f = Frame(type: "hello")
        f.protocolVersion = AgentBrowserProtocolVersion.current
        f.name = identity.name; f.device = identity.device; f.platform = identity.platform
        f.model = identity.model; f.remote = identity.remote; f.clientVersion = identity.clientVersion
        f.app = identity.app
        if identity.headless { f.headless = true }
        f.engine = identity.engine
        if identity.hostsHeadless { f.hostsHeadless = true }
        if identity.tabs { f.hasTabs = true }
        f.viewport = identity.viewport
        return f
    }

    public static func welcome(id: String) -> Frame {
        var f = Frame(type: "welcome"); f.id = .string(id); return f
    }

    public static func call(id: Int, method: String, params: JSONValue?) -> Frame {
        var f = Frame(type: "call"); f.id = .int(id); f.method = method; f.params = params; return f
    }

    public static func result(id: CallID, result: JSONValue) -> Frame {
        var f = Frame(type: "result"); f.id = id; f.result = result; return f
    }

    public static func failure(id: CallID, error: String) -> Frame {
        var f = Frame(type: "result"); f.id = id; f.error = error; return f
    }

    public static func page(url: String, title: String, loading: Bool) -> Frame {
        var f = Frame(type: "page"); f.url = url; f.title = title; f.loading = loading; return f
    }

    public static func console(level: String, text: String) -> Frame {
        var f = Frame(type: "console"); f.level = level; f.text = text; return f
    }

    public static func viewport(_ v: Viewport) -> Frame {
        var f = Frame(type: "viewport"); f.width = v.width; f.height = v.height; return f
    }

    public static func network(_ r: NetworkRequest) -> Frame {
        var f = Frame(type: "network"); f.request = r; return f
    }

    public static func screencastFrame(frameId: Int, data: String, metadata: ScreencastMetadata) -> Frame {
        var f = Frame(type: "screencast_frame"); f.frameId = frameId; f.data = data; f.metadata = metadata; return f
    }

    public static func screencastAck(frameId: Int) -> Frame {
        var f = Frame(type: "screencast_ack"); f.frameId = frameId; return f
    }

    // Viewer → hub

    public static func list(id: Int) -> Frame {
        var f = Frame(type: "list"); f.id = .int(id); return f
    }

    public static func subscribe(id: Int, browser: String, screencast: ScreencastOptions? = nil) -> Frame {
        var f = Frame(type: "subscribe"); f.id = .int(id); f.browser = browser; f.screencast = screencast; return f
    }

    public static func unsubscribe(id: Int, browser: String) -> Frame {
        var f = Frame(type: "unsubscribe"); f.id = .int(id); f.browser = browser; return f
    }

    /// A viewer's call: like a hub's, but naming the browser it's for.
    public static func call(id: Int, browser: String, method: String, params: JSONValue?) -> Frame {
        var f = call(id: id, method: method, params: params); f.browser = browser; return f
    }

    // Hub → viewer

    public static func tabs(_ tabs: [TabInfo], opened: TabOpened? = nil) -> Frame {
        var f = Frame(type: "tabs"); f.tabList = tabs; f.opened = opened; return f
    }

    /// A hub's word on what an agent is doing.
    /// The person checked an item off the checklist: "done" or "problem",
    /// with an optional comment.
    public static func reviewDone(id: String, state: ChecklistItem.Verdict, note: String? = nil) -> Frame {
        var f = Frame(type: "review_done")
        f.id = .string(id)
        f.state = state.rawValue
        f.note = note
        return f
    }

    public static func agentState(_ agent: AgentInfo, state: AgentState, tab: String? = nil, note: String? = nil) -> Frame {
        var f = Frame(type: "agent"); f.agent = agent; f.state = state.rawValue; f.tab = tab; f.note = note; return f
    }

    public static func browserList(_ browsers: [BrowserSummary]) -> Frame {
        var f = Frame(type: "browsers"); f.browsers = browsers; return f
    }

    /// This frame as relayed to a viewer, tagged with its browser.
    public func relayed(from browser: String) -> Frame {
        var f = self; f.browser = browser; return f
    }

    public var identity: BrowserIdentity? {
        guard type == "hello" else { return nil }
        return BrowserIdentity(name: name ?? "Browser", device: device ?? "other", platform: platform, model: model,
                               remote: remote ?? false, headless: headless ?? false, engine: engine,
                               tabs: hasTabs ?? false, clientVersion: clientVersion, app: app,
                               hostsHeadless: hostsHeadless ?? false,
                               viewport: viewport ?? Viewport(width: 0, height: 0))
    }
}

/// A call's id: the hub sends numbers; `welcome` carries the browser's id as
/// a string.
public enum CallID: Codable, Sendable, Hashable {
    case int(Int)
    case string(String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { self = .int(i) } else { self = .string(try c.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .int(let i): try c.encode(i)
        case .string(let s): try c.encode(s)
        }
    }
}

/// The methods a browser answers. Unknown methods get an error result.
public enum BrowserMethod: String, CaseIterable, Sendable {
    case navigate, pageInfo = "page_info", pageContent = "page_content", evaluate, screenshot, interactions
    case elements, waitFor = "wait_for", history, setViewport = "set_viewport", setMedia = "set_media"
    case setColorScheme = "set_color_scheme", setDevice = "set_device", review
    case dom, element, highlight, storage, setCookie = "set_cookie", deleteCookie = "delete_cookie"
    case editStorage = "edit_storage", clearSiteData = "clear_site_data", performance, blockURLs = "block_urls"
    case close
    case screencastStart = "screencast_start", screencastStop = "screencast_stop", dispatchInput = "dispatch_input"
    case tabs, newTab = "new_tab", selectTab = "select_tab", closeTab = "close_tab"

    /// Methods a viewer may not call: they stay with the agent.
    public static let agentOnly: Set<BrowserMethod> = [.review, .close]
}

/// One of a browser's tabs.
public struct TabInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var url: String
    public var title: String
    public var loading: Bool
    public var active: Bool
    /// The agent the tab belongs to: the one that opened it, or that it was
    /// given to (see PROTOCOL.md, An agent's own tab).
    public var agent: AgentInfo?
    /// In an answer to an agent's own call: whether this is that agent's tab.
    public var mine: Bool?

    public init(id: String, url: String = "", title: String = "", loading: Bool = false, active: Bool = false,
                agent: AgentInfo? = nil, mine: Bool? = nil) {
        self.id = id; self.url = url; self.title = title; self.loading = loading; self.active = active
        self.agent = agent; self.mine = mine
    }
}

/// A tab that just opened, in a tabs event.
public struct TabOpened: Codable, Sendable, Equatable {
    public var id: String
    public var url: String
    /// "page" (window.open, target=_blank), "agent" (new_tab) or "user".
    public var by: String

    public init(id: String, url: String, by: String) { self.id = id; self.url = url; self.by = by }
}

/// Which agent made a call.
public struct AgentInfo: Codable, Sendable, Hashable {
    /// claude, codex, cursor, gemini or other.
    public var kind: String
    /// What the agent called itself (MCP clientInfo.name).
    public var name: String?
    /// Stable for one agent connection.
    public var session: String?

    public init(kind: String, name: String? = nil, session: String? = nil) {
        self.kind = kind; self.name = name; self.session = session
    }

    /// The family for an MCP client's name: "claude-code" is claude,
    /// "codex-mcp-client" codex, and so on.
    public static func kind(forClientName name: String) -> String {
        let n = name.lowercased()
        for k in ["claude", "codex", "cursor", "gemini"] where n.contains(k) { return k }
        return "other"
    }

    /// How to name the agent to a person: "Claude", "Codex", or its own name.
    public var displayName: String {
        switch kind {
        case "claude": "Claude"
        case "codex": "Codex"
        case "cursor": "Cursor"
        case "gemini": "Gemini"
        default: name ?? "An agent"
        }
    }
}

/// What an agent is doing.
public enum AgentState: String, Codable, Sendable {
    case working, done, idle, waiting
}


/// One thing an agent asked the person to look at (a review), on their
/// checklist: queued until it reaches a browser, delivered there, checked
/// off by the person (done, or a problem with a comment), or expired. The
/// hub sends a browser its own items, newest first, in a `checklist` frame.
public struct ChecklistItem: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable { case queued, delivered, checked, expired }
    public enum Verdict: String, Codable, Sendable { case done, problem }

    public var id: String
    public var url: String
    public var note: String
    /// The agent that asked, by name (or kind).
    public var agent: String?
    public var state: State
    public var verdict: Verdict?
    /// The person's comment, with a problem.
    public var comment: String?
    public var requestedAt: Date?

    public init(id: String, url: String, note: String = "", agent: String? = nil, state: State = .delivered,
                verdict: Verdict? = nil, comment: String? = nil, requestedAt: Date? = nil) {
        self.id = id; self.url = url; self.note = note; self.agent = agent; self.state = state
        self.verdict = verdict; self.comment = comment; self.requestedAt = requestedAt
    }

    /// Still waiting for the person.
    public var isOpen: Bool { state == .queued || state == .delivered }

    enum CodingKeys: String, CodingKey { case id, url, note, agent, state, verdict, comment, requestedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        agent = try c.decodeIfPresent(String.self, forKey: .agent)
        // An unknown state from a newer hub reads as delivered.
        state = (try? c.decodeIfPresent(State.self, forKey: .state)) ?? .delivered
        verdict = try? c.decodeIfPresent(Verdict.self, forKey: .verdict)
        comment = try c.decodeIfPresent(String.self, forKey: .comment)
        // RFC 3339 text, or seconds or milliseconds since 1970.
        if let text = try? c.decodeIfPresent(String.self, forKey: .requestedAt) {
            requestedAt = ISO8601DateFormatter.flexible(text)
        } else if let n = try? c.decodeIfPresent(Double.self, forKey: .requestedAt) {
            requestedAt = Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n)
        } else {
            requestedAt = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(url, forKey: .url)
        try c.encode(note, forKey: .note)
        try c.encodeIfPresent(agent, forKey: .agent)
        try c.encode(state, forKey: .state)
        try c.encodeIfPresent(verdict, forKey: .verdict)
        try c.encodeIfPresent(comment, forKey: .comment)
        try c.encodeIfPresent(requestedAt.map { ISO8601DateFormatter().string(from: $0) }, forKey: .requestedAt)
    }
}

extension ISO8601DateFormatter {
    /// RFC 3339, with or without fractional seconds.
    static func flexible(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }
}
