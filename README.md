# agent-browser-kit

Make a `WKWebView` a browser that coding agents can drive, and the person
beside them can review in.

A **hub** runs next to the agent: on the developer's machine, usually behind
an MCP server or a CLI. **Browsers** connect to it over a websocket and say who
they are. Then the agent can open pages, read them, click and type, take
screenshots, follow console output and network traffic, change devices, and
ask the developer to look at something (`review`). A phone works as well as
the Mac beside it, so an agent can check its work on a real device.

```
agent ──MCP/CLI──▶ hub ◀──websocket── browser (WKWebView: iPhone, iPad, Mac, Vision Pro)
```

## Products

| Product | What it is |
|---|---|
| `AgentBrowserProtocol` | The wire format: frames, identities, network requests, device presets and a websocket transport. No WebKit. |
| `AgentBrowserScripts` | The page scripts: console and network capture, Web Vitals, element queries, interactions, DOM inspection and storage, as JavaScript resources. |
| `AgentBrowserClient` | Makes your `WKWebView` a browser: answers the hub's calls and reports page, console and network events. |
| `AgentBrowserHub` | A reference hub in Swift, with a loopback websocket server. Use it as-is, or as the reference for writing one in another language. |

Requires Swift 6 and iOS 18, macOS 15 or visionOS 2.

```swift
.package(url: "https://github.com/adrum/agent-browser-kit", from: "0.1.0")
```

## A browser

The client brings no UI and takes none of the web view's delegates, so
navigation policy, certificate trust, new windows and everything you draw
stay yours.

```swift
import AgentBrowserClient
import AgentBrowserProtocol
import WebKit

let client = AgentBrowserClient(
    identity: BrowserIdentity(name: "Alex's iPhone", device: "iphone", remote: true,
                              viewport: Viewport(width: 393, height: 852)),
    hooks: .init(
        // A phone can't resize: report the size it is.
        setViewport: { _, _ in Viewport(width: 393, height: 852) },
        setColorScheme: { scheme in /* set overrideUserInterfaceStyle */ },
        show: { forReview in /* bring the browser forward */ }))

let config = WKWebViewConfiguration()
client.configure(config)                       // before making the web view
let webView = WKWebView(frame: .zero, configuration: config)
client.attach(webView)

Task {
    for await event in client.events() {
        if case .review(let url, let note) = event { /* show the note */ }
    }
}

// The hub publishes a URL and a token; reconnect by calling run again.
try await client.run(WebSocketTransport(hubURL: hubURL, token: token))
```

`hooks` can also be set after `init`, once the web view they need exists.

Pick a stable `name`. The hub queues review requests for a browser that's
away, and gives them to it when it reconnects with that name.

`WebSocketTransport` takes a `URLSession`, so a configuration with a proxy or
a custom trust policy works unchanged. Anything else that carries text
messages both ways can implement `AgentBrowserTransport`.

## A hub

```swift
import AgentBrowserHub

let hub = AgentBrowserHub()
let server = try WebSocketHubServer(hub: hub)   // 127.0.0.1, random port and token
try await server.start()
let info = server.connectionInfo!               // write it where only the user can read it

let page = try await hub.call(method: "navigate", params: ["url": .string("https://app.test/")])
let review = try await hub.requestReview(url: "https://app.test/checkout", note: "Does the total look right?")
```

The server listens on loopback only. A browser on another device reaches it
through a tunnel you already trust, such as an SSH port forward or a VPN.

## Protocol

[PROTOCOL.md](PROTOCOL.md) describes the frames and every method, for writing
a hub or a browser in another language.

## License

MIT. See [LICENSE](LICENSE).
