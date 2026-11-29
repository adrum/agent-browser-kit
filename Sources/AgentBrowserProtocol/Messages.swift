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
    public var clientVersion: String?
    public var viewport: Viewport

    public init(name: String, device: String, platform: String? = nil, model: String? = nil,
                remote: Bool = false, headless: Bool = false, engine: String? = nil, clientVersion: String? = nil,
                viewport: Viewport) {
        self.name = name
        self.device = device
        self.platform = platform
        self.model = model
        self.remote = remote
        self.headless = headless
        self.engine = engine
        self.clientVersion = clientVersion
        self.viewport = viewport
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

    public init(id: String, url: String, method: String? = nil, type: String? = nil, status: Int? = nil,
                started: Double? = nil, duration: Double? = nil, size: Int? = nil, error: String? = nil,
                done: Bool? = nil, requestHeaders: [String: String]? = nil, responseHeaders: [String: String]? = nil,
                requestBody: String? = nil, responseBody: String? = nil, page: String? = nil) {
        self.id = id; self.url = url; self.method = method; self.type = type; self.status = status
        self.started = started; self.duration = duration; self.size = size; self.error = error; self.done = done
        self.requestHeaders = requestHeaders; self.responseHeaders = responseHeaders
        self.requestBody = requestBody; self.responseBody = responseBody; self.page = page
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
    public var clientVersion: String?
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

    public init(type: String) { self.type = type }

    public static func hello(_ identity: BrowserIdentity) -> Frame {
        var f = Frame(type: "hello")
        f.protocolVersion = AgentBrowserProtocolVersion.current
        f.name = identity.name; f.device = identity.device; f.platform = identity.platform
        f.model = identity.model; f.remote = identity.remote; f.clientVersion = identity.clientVersion
        if identity.headless { f.headless = true }
        f.engine = identity.engine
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
                               clientVersion: clientVersion, viewport: viewport ?? Viewport(width: 0, height: 0))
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

    /// Methods a viewer may not call: they stay with the agent.
    public static let agentOnly: Set<BrowserMethod> = [.review, .close]
}
