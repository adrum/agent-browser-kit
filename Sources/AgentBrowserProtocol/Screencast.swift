import Foundation

/// How a screencast should run: the `screencast_start` params, and what a
/// viewer asks for when it subscribes.
public struct ScreencastOptions: Codable, Sendable, Equatable {
    /// The largest image to send, in image pixels.
    public var maxWidth: Int?
    public var maxHeight: Int?
    /// JPEG quality, 1–100 (60 when omitted).
    public var quality: Int?
    /// Send every nth paint (1 when omitted).
    public var everyNthFrame: Int?

    public init(maxWidth: Int? = nil, maxHeight: Int? = nil, quality: Int? = nil, everyNthFrame: Int? = nil) {
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.quality = quality
        self.everyNthFrame = everyNthFrame
    }

    public init(params: [String: JSONValue]) {
        self.init(maxWidth: params["maxWidth"]?.int, maxHeight: params["maxHeight"]?.int,
                  quality: params["quality"]?.int, everyNthFrame: params["everyNthFrame"]?.int)
    }

    public var params: [String: JSONValue] {
        var p: [String: JSONValue] = [:]
        if let maxWidth { p["maxWidth"] = .number(Double(maxWidth)) }
        if let maxHeight { p["maxHeight"] = .number(Double(maxHeight)) }
        if let quality { p["quality"] = .number(Double(quality)) }
        if let everyNthFrame { p["everyNthFrame"] = .number(Double(everyNthFrame)) }
        return p
    }

    /// The largest of each setting, for one screencast serving several
    /// viewers. Unset stays unset only if every side leaves it unset.
    public func merged(with other: ScreencastOptions) -> ScreencastOptions {
        func bigger(_ a: Int?, _ b: Int?) -> Int? { a.map { x in max(x, b ?? x) } ?? b }
        func smaller(_ a: Int?, _ b: Int?) -> Int? { a.map { x in min(x, b ?? x) } ?? b }
        return ScreencastOptions(maxWidth: bigger(maxWidth, other.maxWidth), maxHeight: bigger(maxHeight, other.maxHeight),
                                 quality: bigger(quality, other.quality),
                                 everyNthFrame: smaller(everyNthFrame, other.everyNthFrame))
    }
}

/// What a screencast frame shows. Sizes and scroll offsets are CSS pixels.
public struct ScreencastMetadata: Codable, Sendable, Equatable {
    public var width: Int
    public var height: Int
    public var deviceScaleFactor: Double
    public var scrollX: Double
    public var scrollY: Double
    /// Unix time in milliseconds.
    public var timestamp: Double

    public init(width: Int, height: Int, deviceScaleFactor: Double, scrollX: Double = 0, scrollY: Double = 0,
                timestamp: Double = Date().timeIntervalSince1970 * 1000) {
        self.width = width
        self.height = height
        self.deviceScaleFactor = deviceScaleFactor
        self.scrollX = scrollX
        self.scrollY = scrollY
        self.timestamp = timestamp
    }
}

/// One input event for `dispatch_input`. Coordinates are CSS pixels from the
/// viewport's top left. The fields follow the Chrome DevTools Protocol's
/// Input.dispatch*Event.
public struct InputEvent: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case mouse, wheel, key, touch }

    public struct Modifiers: OptionSet, Codable, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let alt = Modifiers(rawValue: 1)
        public static let control = Modifiers(rawValue: 2)
        public static let meta = Modifiers(rawValue: 4)
        public static let shift = Modifiers(rawValue: 8)
    }

    public struct TouchPoint: Codable, Sendable, Equatable {
        public var id: Int
        public var x: Double
        public var y: Double
        public init(id: Int, x: Double, y: Double) { self.id = id; self.x = x; self.y = y }
    }

    public var kind: Kind
    /// mouse: pressed, released, moved. key: down, up, char. touch: start,
    /// move, end, cancel.
    public var type: String?
    public var x: Double?
    public var y: Double?
    /// left, middle, right or none.
    public var button: String?
    public var clickCount: Int?
    public var deltaX: Double?
    public var deltaY: Double?
    /// As in KeyboardEvent.key.
    public var key: String?
    public var code: String?
    /// The legacy KeyboardEvent.keyCode; browsers that need it derive it from
    /// `key` when it's missing.
    public var keyCode: Int?
    public var text: String?
    public var points: [TouchPoint]?
    public var modifiers: Int?

    public init(kind: Kind, type: String? = nil, x: Double? = nil, y: Double? = nil, button: String? = nil,
                clickCount: Int? = nil, deltaX: Double? = nil, deltaY: Double? = nil, key: String? = nil,
                code: String? = nil, keyCode: Int? = nil, text: String? = nil, points: [TouchPoint]? = nil,
                modifiers: Modifiers = []) {
        self.kind = kind; self.type = type; self.x = x; self.y = y; self.button = button
        self.clickCount = clickCount; self.deltaX = deltaX; self.deltaY = deltaY; self.key = key
        self.code = code; self.keyCode = keyCode; self.text = text; self.points = points
        self.modifiers = modifiers.isEmpty ? nil : modifiers.rawValue
    }

    public static func mouse(_ type: String, x: Double, y: Double, button: String = "left", clickCount: Int = 1,
                             modifiers: Modifiers = []) -> InputEvent {
        InputEvent(kind: .mouse, type: type, x: x, y: y, button: button, clickCount: clickCount, modifiers: modifiers)
    }

    /// A press and release at one point.
    public static func click(x: Double, y: Double, modifiers: Modifiers = []) -> [InputEvent] {
        [.mouse("pressed", x: x, y: y, modifiers: modifiers), .mouse("released", x: x, y: y, modifiers: modifiers)]
    }

    public static func wheel(x: Double, y: Double, deltaX: Double, deltaY: Double, modifiers: Modifiers = []) -> InputEvent {
        InputEvent(kind: .wheel, x: x, y: y, deltaX: deltaX, deltaY: deltaY, modifiers: modifiers)
    }

    public static func key(_ type: String, key: String, code: String? = nil, keyCode: Int? = nil, text: String? = nil,
                           modifiers: Modifiers = []) -> InputEvent {
        InputEvent(kind: .key, type: type, key: key, code: code, keyCode: keyCode, text: text, modifiers: modifiers)
    }

    public static func touch(_ type: String, points: [TouchPoint], modifiers: Modifiers = []) -> InputEvent {
        InputEvent(kind: .touch, type: type, points: points, modifiers: modifiers)
    }

    /// As `dispatch_input` params.
    public static func params(_ events: [InputEvent]) -> [String: JSONValue] {
        let data = (try? JSONEncoder().encode(events)) ?? Data("[]".utf8)
        return ["events": (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .array([])]
    }
}

/// A browser as a hub lists it to viewers.
public struct BrowserSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var device: String
    public var platform: String?
    /// "webkit" when the browser didn't say.
    public var engine: String
    public var headless: Bool
    public var remote: Bool
    /// The app, when the browser said (BrowserIdentity.app).
    public var app: String?
    public var url: String
    public var title: String
    public var loading: Bool
    public var viewport: Viewport

    public init(id: String, identity: BrowserIdentity, url: String = "", title: String = "", loading: Bool = false) {
        self.id = id
        name = identity.name
        device = identity.device
        platform = identity.platform
        engine = identity.engine ?? "webkit"
        headless = identity.headless
        remote = identity.remote
        app = identity.app
        self.url = url
        self.title = title
        self.loading = loading
        viewport = identity.viewport
    }

    /// Fields a hub leaves out take their defaults: a browser that names no
    /// engine is WebKit, and one that doesn't say it's headless isn't.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        device = try c.decodeIfPresent(String.self, forKey: .device) ?? "other"
        platform = try c.decodeIfPresent(String.self, forKey: .platform)
        engine = try c.decodeIfPresent(String.self, forKey: .engine).flatMap { $0.isEmpty ? nil : $0 } ?? "webkit"
        headless = try c.decodeIfPresent(Bool.self, forKey: .headless) ?? false
        remote = try c.decodeIfPresent(Bool.self, forKey: .remote) ?? false
        app = try c.decodeIfPresent(String.self, forKey: .app)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        loading = try c.decodeIfPresent(Bool.self, forKey: .loading) ?? false
        viewport = try c.decodeIfPresent(Viewport.self, forKey: .viewport) ?? Viewport(width: 0, height: 0)
    }
}
