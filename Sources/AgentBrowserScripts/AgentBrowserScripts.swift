import Foundation

/// The page scripts a browser injects to answer agents: plain JavaScript, so
/// any WebKit (or other) web view can use them. Scripts marked "user script"
/// are injected at document start; the rest are function bodies run with
/// WKWebView.callAsyncJavaScript and named arguments.
///
/// They report to the native side through
/// `window.webkit.messageHandlers.<name>`: `agentConsole`, `agentNetwork`
/// and `agentPick`. A non-WebKit host can provide a shim of that shape.
public enum AgentBrowserScripts {
    /// Message handler names the scripts post to.
    public enum Handler {
        public static let console = "agentConsole"
        public static let network = "agentNetwork"
        public static let pick = "agentPick"
    }

    // User scripts (document start).
    public static var console: String { load("console") }
    public static var network: String { load("network") }
    /// Main frame only.
    public static var vitals: String { load("vitals") }

    // Function bodies.
    /// With the agent's cursor: arguments actions, showCursor, cursorColor.
    public static var interactions: String { load("agent-cursor") + "\n" + load("interactions") }
    public static var elements: String { load("elements") }
    public static var waitFor: String { load("wait-for") }
    public static var domTree: String { load("selector") + "\n" + load("dom-tree") }
    public static var element: String { load("selector") + "\n" + load("element") }
    public static var highlight: String { load("highlight") }
    public static var pick: String { load("selector") + "\n" + load("pick") }
    public static var webStorage: String { load("web-storage") }
    public static var editStorage: String { load("edit-storage") }
    public static var performance: String { load("performance") }
    public static var dispatchInput: String { load("dispatch-input") }

    private static func load(_ name: String) -> String {
        guard let url = Bundle.module.url(forResource: name, withExtension: "js", subdirectory: "Scripts"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            fatalError("AgentBrowserScripts: missing \(name).js")
        }
        return text
    }
}
