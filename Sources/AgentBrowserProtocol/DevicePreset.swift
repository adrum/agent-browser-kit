/// Named device sizes for `set_device`. A hub may send `{"preset": id}` and
/// leave the browser to resolve it, or send the width, height and user agent
/// itself; browsers accept both. `desktop` (or an empty preset, or "reset")
/// restores the browser's own user agent.
public struct DevicePreset: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let width: Int
    public let height: Int
    /// nil means the browser's own.
    public let userAgent: String?

    public init(id: String, name: String, width: Int, height: Int, userAgent: String?) {
        self.id = id; self.name = name; self.width = width; self.height = height; self.userAgent = userAgent
    }

    static let iPhoneUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    static let iPadUA = "Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    public static let all: [DevicePreset] = [
        DevicePreset(id: "desktop", name: "Desktop", width: 1280, height: 800, userAgent: nil),
        DevicePreset(id: "laptop", name: "Laptop", width: 1440, height: 900, userAgent: nil),
        DevicePreset(id: "iphone", name: "iPhone", width: 393, height: 852, userAgent: iPhoneUA),
        DevicePreset(id: "iphone-pro-max", name: "iPhone Pro Max", width: 440, height: 956, userAgent: iPhoneUA),
        DevicePreset(id: "ipad", name: "iPad", width: 820, height: 1180, userAgent: iPadUA),
        DevicePreset(id: "ipad-landscape", name: "iPad (landscape)", width: 1180, height: 820, userAgent: iPadUA),
    ]

    /// The preset with this id; "", "reset" and unknown-but-empty mean desktop.
    public static func named(_ id: String) -> DevicePreset? {
        let wanted = id.isEmpty || id == "reset" ? "desktop" : id
        return all.first { $0.id == wanted }
    }
}
