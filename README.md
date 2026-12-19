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
                    ▲
                    └──websocket── viewer (shows a browser's screencast and sends it input)
```

A **viewer** shows someone a browser that runs elsewhere, such as a phone
showing a Chromium page running on the Mac, and lets them use it.

## Products

| Product | What it is |
|---|---|
| `AgentBrowserProtocol` | The wire format: frames, identities, network requests, device presets and a websocket transport. No WebKit. |
| `AgentBrowserScripts` | The page scripts: console and network capture, Web Vitals, element queries, interactions, DOM inspection and storage, as JavaScript resources. |
| `AgentBrowserClient` | Makes your `WKWebView` a browser: answers the hub's calls and reports page, console and network events. |
| `AgentBrowserHub` | A reference hub in Swift, with a loopback websocket server. Use it as-is, or as the reference for writing one in another language. |
| `AgentBrowserViewer` | The viewer side: list a hub's browsers, follow one's page and screencast, and send it calls and input. No WebKit. |

Requires Swift 6 and iOS 18, macOS 15 or visionOS 2.

```swift
.package(url: "https://github.com/adrum/agent-browser-kit", from: "0.10.0")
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

## A viewer

```swift
import AgentBrowserViewer

// The hub's /view endpoint, with the same token.
let viewer = AgentBrowserViewer(transport: WebSocketTransport(hubURL: viewURL, token: token))
Task { try await viewer.run() }

let browser = try await viewer.subscribe("chromium-1", screencast: ScreencastOptions(maxWidth: 1200))
for await event in await viewer.events() {
    if case .frame(_, let frame) = event { /* draw frame.jpeg */ }
}
// Coordinates are the page's CSS pixels: scale from the image by metadata.width.
try await viewer.dispatch(browser.id, InputEvent.click(x: 40, y: 80))
```

Viewers can call every method except `review` and `close`, which stay with
the agent. The hub runs each browser's screencast for all its viewers at
once and drops frames for a slow one, so a phone on a poor connection
doesn't slow the browser down.

## Rust

`rust/` is a client for browsers that aren't a `WKWebView` (WebView2, WPE
WebKit, a Chromium embed): the crate `agent-browser-kit`. Implement its
`Browser` trait for your tabs (load a page, run a script, take a
screenshot) and `Client::connect` answers the hub's calls with the same page
scripts as the Swift client, read from `Sources/AgentBrowserScripts`. An
engine without `window.webkit.messageHandlers` injects
`scripts::message_shim` first and passes what it posts to
`Handle::page_message`.

```toml
agent-browser-kit = { git = "https://github.com/adrum/agent-browser-kit" }
```

## Protocol

[PROTOCOL.md](PROTOCOL.md) describes the frames and every method, for writing
a hub or a browser in another language.

## License

MIT. See [LICENSE](LICENSE).
