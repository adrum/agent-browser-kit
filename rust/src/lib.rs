//! agent-browser-kit for Rust: make any web view a browser that coding agents
//! can drive through a hub (see PROTOCOL.md at the repository's root).
//!
//! The embedder implements [`Browser`] for its tabs: load a page, run a
//! script, take a screenshot. [`Client`] connects to the hub, says who the
//! browser is, answers the hub's calls (most of them with the same page
//! scripts the Swift client uses, see [`scripts`]) and sends the events the
//! embedder reports through [`Handle`].
//!
//! ```no_run
//! # use agent_browser_kit::*;
//! # fn browser() -> std::sync::Arc<dyn Browser> { unimplemented!() }
//! let identity = Identity::new("Alex's PC", "other", "Windows 11");
//! let handle = Client::connect("ws://127.0.0.1:52811/connect", "token", identity, browser()).unwrap();
//! handle.page("t1", "https://app.test/", "App", false);
//! ```
//!
//! It's synchronous: the connection has a thread of its own, and each call
//! runs on another, so a [`Browser`] method may block until its engine
//! answers (it must not need the hub's thread to do so).

pub mod scripts;

use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::net::TcpStream;
use std::sync::mpsc::{self, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;
use tungstenite::{Message, WebSocket};

pub const PROTOCOL_VERSION: u32 = 1;

/// Who the browser is, sent in `hello`.
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Identity {
    pub protocol_version: u32,
    /// Should survive relaunches: queued reviews are matched by name.
    pub name: String,
    /// `mac`, `iphone`, `ipad`, `vision` or `other`.
    pub device: String,
    pub platform: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
    pub remote: bool,
    pub client_version: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub app: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub engine: Option<String>,
    pub viewport: Viewport,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub tabs: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub headless: bool,
}

impl Identity {
    pub fn new(name: &str, device: &str, platform: &str) -> Self {
        Identity {
            protocol_version: PROTOCOL_VERSION,
            name: name.into(),
            device: device.into(),
            platform: platform.into(),
            model: None,
            remote: true,
            client_version: env!("CARGO_PKG_VERSION").into(),
            app: None,
            engine: None,
            viewport: Viewport { width: 0, height: 0 },
            tabs: true,
            headless: false,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Viewport {
    pub width: i64,
    pub height: i64,
}

/// A tab, as `tabs` lists it.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct Tab {
    pub id: String,
    pub url: String,
    pub title: String,
    pub loading: bool,
    pub active: bool,
}

/// What a page is showing.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct PageInfo {
    pub url: String,
    pub title: String,
    pub loading: bool,
    pub viewport: Viewport,
}

pub type Result<T> = std::result::Result<T, String>;

/// What the embedder's browser does. `tab` is a tab's id, or `None` for the
/// active tab. Methods may block (they run on a thread of their own).
/// Methods with defaults are optional; the default refuses or does nothing.
pub trait Browser: Send + Sync + 'static {
    fn tabs(&self) -> Vec<Tab>;
    fn page_info(&self, tab: Option<&str>) -> Result<PageInfo>;
    /// Loads `url` and returns once it has loaded (or a minute has passed).
    fn navigate(&self, tab: Option<&str>, url: &str) -> Result<()>;
    /// `back`, `forward` or `reload`, returning once loaded.
    fn history(&self, tab: Option<&str>, action: &str) -> Result<()>;
    /// Runs `script`, an expression that may evaluate to a promise, in the
    /// page, and returns its value as JSON. A thrown error's message is the
    /// error.
    fn evaluate(&self, tab: Option<&str>, script: &str) -> Result<Value>;
    /// The visible page (or the whole page) as PNG bytes.
    fn screenshot(&self, tab: Option<&str>, full_page: bool) -> Result<Vec<u8>>;

    fn new_tab(&self, _url: Option<&str>, _activate: bool) -> Result<Tab> { Err("this browser has one tab".into()) }
    fn select_tab(&self, _id: &str) -> Result<Tab> { Err("this browser has one tab".into()) }
    fn close_tab(&self, _id: &str) -> Result<()> { Err("this browser has one tab".into()) }
    /// Resizes the page if it can, returning the size achieved.
    fn set_viewport(&self, _width: i64, _height: i64) -> Viewport { Viewport::default() }
    /// `dark`, `light`, or empty for the system's.
    fn set_color_scheme(&self, _scheme: &str) -> Result<()> { Err("this browser can't change its color scheme".into()) }
    /// A user agent, or `None` for the browser's own; the page reloads.
    fn set_user_agent(&self, _tab: Option<&str>, _user_agent: Option<&str>) -> Result<()> {
        Err("this browser can't change its user agent".into())
    }
    /// `print`, `screen`, or empty.
    fn set_media(&self, _tab: Option<&str>, _media: &str) -> Result<()> { Err("this browser can't emulate media".into()) }
    /// An agent asks the person to look at `url`: open it and show `note`.
    fn review(&self, _url: &str, _note: &str, _id: Option<&str>, _agent: Option<&str>) -> Result<()> {
        Err("this browser can't show reviews".into())
    }
    /// Whether agents may use this page (an empty URL is always allowed).
    fn agents_may_use(&self, _url: &str) -> bool { true }
    /// The hub's checklist for this browser, newest first.
    fn checklist(&self, _items: Vec<Value>) {}
    /// Connected (with the hub's id for the browser) or disconnected.
    fn connection_changed(&self, _browser_id: Option<&str>) {}
}

/// Methods that don't touch a page's content: allowed whatever page a tab is on.
const PAGELESS: &[&str] = &[
    "set_viewport", "set_media", "set_color_scheme", "set_device", "tabs", "close", "screencast_stop",
    "block_urls", "history", "new_tab", "select_tab", "close_tab",
];

/// Connects to a hub.
pub struct Client;

impl Client {
    /// Connects to `url` (the hub's `/connect`, usually through a tunnel)
    /// with `token`, says hello, and keeps answering calls until the
    /// connection drops. Returns once the hub has welcomed the browser.
    pub fn connect(url: &str, token: &str, identity: Identity, browser: Arc<dyn Browser>) -> Result<Handle> {
        let sep = if url.contains('?') { '&' } else { '?' };
        let (mut socket, _) = tungstenite::connect(format!("{url}{sep}token={token}")).map_err(|e| e.to_string())?;
        let hello = merge(json!({ "type": "hello" }), serde_json::to_value(&identity).map_err(|e| e.to_string())?);
        socket.send(Message::text(hello.to_string())).map_err(|e| e.to_string())?;
        let browser_id = loop {
            match socket.read().map_err(|e| e.to_string())? {
                Message::Text(text) => {
                    let frame: Value = serde_json::from_str(&text).map_err(|e| e.to_string())?;
                    if frame["type"] == "welcome" {
                        break frame["id"].as_str().unwrap_or_default().to_string();
                    }
                }
                Message::Close(_) => return Err("the hub closed the connection".into()),
                _ => {}
            }
        };
        browser.connection_changed(Some(&browser_id));
        // Reads time out now and then, so the thread can write between.
        set_read_timeout(&socket, Some(Duration::from_millis(50)));
        let (out, outgoing) = mpsc::channel::<Value>();
        let handle = Handle { out: out.clone(), browser_id, alive: Arc::new(Mutex::new(true)) };
        let alive = handle.alive.clone();
        thread::spawn(move || {
            let reason = run(&mut socket, &outgoing, &out, &browser);
            *alive.lock().unwrap_or_else(|e| e.into_inner()) = false;
            let _ = reason;
            browser.connection_changed(None);
        });
        Ok(handle)
    }
}

fn set_read_timeout(socket: &WebSocket<tungstenite::stream::MaybeTlsStream<TcpStream>>, timeout: Option<Duration>) {
    if let tungstenite::stream::MaybeTlsStream::Plain(stream) = socket.get_ref() {
        let _ = stream.set_read_timeout(timeout);
    }
}

fn run(
    socket: &mut WebSocket<tungstenite::stream::MaybeTlsStream<TcpStream>>,
    outgoing: &mpsc::Receiver<Value>,
    out: &Sender<Value>,
    browser: &Arc<dyn Browser>,
) -> String {
    loop {
        while let Ok(frame) = outgoing.try_recv() {
            if frame.get("type").and_then(Value::as_str) == Some("__close") {
                let _ = socket.close(None);
                return "closed".into();
            }
            if let Err(e) = socket.send(Message::text(frame.to_string())) {
                return e.to_string();
            }
        }
        match socket.read() {
            Ok(Message::Text(text)) => {
                let Ok(frame) = serde_json::from_str::<Value>(&text) else { continue };
                received(frame, out, browser);
            }
            Ok(Message::Close(_)) => return "the hub closed the connection".into(),
            Ok(_) => {}
            Err(tungstenite::Error::Io(e))
                if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {}
            Err(e) => return e.to_string(),
        }
    }
}

fn received(frame: Value, out: &Sender<Value>, browser: &Arc<dyn Browser>) {
    match frame["type"].as_str() {
        Some("call") => {
            let id = frame["id"].clone();
            let method = frame["method"].as_str().unwrap_or_default().to_string();
            let params = frame["params"].as_object().cloned().unwrap_or_default();
            let (out, browser) = (out.clone(), browser.clone());
            thread::spawn(move || {
                let answer = match perform(browser.as_ref(), &method, &params) {
                    Ok(result) => json!({ "type": "result", "id": id, "result": result }),
                    Err(error) => json!({ "type": "result", "id": id, "error": error }),
                };
                let _ = out.send(answer);
            });
        }
        Some("checklist") => browser.checklist(frame["items"].as_array().cloned().unwrap_or_default()),
        _ => {}
    }
}

/// The connection, for sending events. Cheap to clone.
#[derive(Clone)]
pub struct Handle {
    out: Sender<Value>,
    browser_id: String,
    alive: Arc<Mutex<bool>>,
}

impl Handle {
    /// The hub's id for this browser.
    pub fn browser_id(&self) -> &str { &self.browser_id }
    pub fn is_connected(&self) -> bool { *self.alive.lock().unwrap_or_else(|e| e.into_inner()) }

    fn send(&self, frame: Value) { let _ = self.out.send(frame); }

    /// A tab's page or loading state changed. The embedder hides pages agents
    /// may not use by passing empty `url` and `title`; [`Handle::page_for`]
    /// does that with [`Browser::agents_may_use`].
    pub fn page(&self, tab: &str, url: &str, title: &str, loading: bool) {
        self.send(json!({ "type": "page", "tab": tab, "url": url, "title": title, "loading": loading }));
    }

    /// `page`, hiding the address and title of a page agents may not use.
    pub fn page_for(&self, browser: &dyn Browser, tab: &str, url: &str, title: &str, loading: bool) {
        let shown = url.is_empty() || browser.agents_may_use(url);
        self.page(tab, if shown { url } else { "" }, if shown { title } else { "" }, loading);
    }

    /// Tabs opened, closed or changed; `opened` with the tab just opened and
    /// who opened it (`page`, `agent` or `user`).
    pub fn tabs(&self, tabs: &[Tab], opened: Option<(&str, &str, &str)>) {
        let mut frame = json!({ "type": "tabs", "tabs": tabs });
        if let Some((id, url, by)) = opened {
            frame["opened"] = json!({ "id": id, "url": url, "by": by });
        }
        self.send(frame);
    }

    pub fn viewport(&self, viewport: Viewport) {
        self.send(json!({ "type": "viewport", "width": viewport.width, "height": viewport.height }));
    }

    /// A message from the page scripts, as the shim posts it
    /// (`{ "handler", "body" }`), or a handler's name and body: console and
    /// network events go to the hub; other handlers are the embedder's.
    /// Report only the page's own origin's (see PROTOCOL.md).
    pub fn page_message(&self, tab: &str, handler: &str, body: &Value) {
        match handler {
            scripts::CONSOLE_HANDLER => self.send(json!({
                "type": "console", "tab": tab,
                "level": body["level"].as_str().unwrap_or("log"), "text": body["text"].as_str().unwrap_or_default(),
            })),
            scripts::NETWORK_HANDLER => self.send(json!({ "type": "network", "tab": tab, "request": body })),
            _ => {}
        }
    }

    /// The person checked off a checklist item: `done` or `problem`.
    pub fn review_done(&self, id: &str, state: &str, note: Option<&str>) {
        let mut frame = json!({ "type": "review_done", "id": id, "state": state });
        if let Some(note) = note { frame["note"] = json!(note); }
        self.send(frame);
    }

    /// Disconnects.
    pub fn close(&self) { self.send(json!({ "type": "__close" })); }
}

fn merge(mut a: Value, b: Value) -> Value {
    if let (Some(a), Value::Object(b)) = (a.as_object_mut(), b) {
        a.extend(b);
    }
    a
}

// MARK: Methods

/// Answers one method, as the Swift client does. Public so an embedder can
/// run the same operations from its own UI.
pub fn perform(browser: &dyn Browser, method: &str, params: &Map<String, Value>) -> Result<Value> {
    let s = |k: &str| params.get(k).and_then(Value::as_str).unwrap_or_default().to_string();
    let int = |k: &str, default: i64| params.get(k).and_then(Value::as_i64).unwrap_or(default);
    let boolean = |k: &str, default: bool| params.get(k).and_then(Value::as_bool).unwrap_or(default);
    let tab_owned = params.get("tab").and_then(Value::as_str).map(str::to_string);
    let tab = tab_owned.as_deref();

    // Agents may not open, or use, a page the browser keeps from them.
    if matches!(method, "navigate" | "review" | "new_tab") && !s("url").is_empty() && !browser.agents_may_use(&s("url")) {
        return Err("this browser doesn't let agents open that site; the person using it can allow sites in its settings".into());
    }
    if !PAGELESS.contains(&method) && !matches!(method, "navigate" | "review") {
        let url = browser.page_info(tab).map(|p| p.url).unwrap_or_default();
        if !url.is_empty() && url != "about:blank" && !browser.agents_may_use(&url) {
            return Err("this browser doesn't let agents use the page this tab is on".into());
        }
    }
    let run = |body: &str, args: Value| browser.evaluate(tab, &scripts::call(body, &args));

    match method {
        "navigate" => {
            let url = s("url");
            if !url.contains("://") && !url.starts_with("about:") && !url.starts_with("data:") {
                return Err("navigate needs a full URL, like https://example.test/".into());
            }
            browser.navigate(tab, &url)?;
            page_info(browser, tab)
        }
        "page_info" => page_info(browser, tab),
        "page_content" => {
            let info = browser.page_info(tab)?;
            let text = browser.evaluate(tab, "document.body ? document.body.innerText : ''")?;
            Ok(json!({ "url": info.url, "title": info.title, "text": text.as_str().unwrap_or_default() }))
        }
        "evaluate" => Ok(json!({ "value": run(&s("script"), json!({}))? })),
        "screenshot" => {
            use base64::Engine;
            let png = browser.screenshot(tab, boolean("fullPage", false))?;
            Ok(json!({ "png": base64::engine::general_purpose::STANDARD.encode(png) }))
        }
        "interactions" => {
            let actions = params.get("actions").cloned().unwrap_or(json!([])).to_string();
            let results = run(&scripts::interactions(), json!({ "actions": actions, "showCursor": true, "cursorColor": "" }))?;
            Ok(json!({ "results": results }))
        }
        "elements" => run(scripts::ELEMENTS, json!({ "selector": s("selector"), "limit": int("limit", 200) })),
        "wait_for" => run(scripts::WAIT_FOR, json!({
            "selector": s("selector"), "text": s("text"), "gone": boolean("gone", false),
            "visible": boolean("visible", true), "timeout": int("timeout", 10_000).clamp(100, 60_000),
        })),
        "history" => {
            let action = s("action");
            if !matches!(action.as_str(), "back" | "forward" | "reload") {
                return Err("history's action is back, forward or reload".into());
            }
            browser.history(tab, &action)?;
            page_info(browser, tab)
        }
        "set_viewport" => {
            let v = browser.set_viewport(int("width", 0), int("height", 0));
            Ok(json!({ "width": v.width, "height": v.height }))
        }
        "set_media" => browser.set_media(tab, &s("media")).map(|_| json!({})),
        "set_color_scheme" => {
            browser.set_color_scheme(&s("scheme"))?;
            Ok(json!({ "scheme": if s("scheme").is_empty() { "system".into() } else { s("scheme") } }))
        }
        "set_device" => {
            let (id, width, height, ua) = match params.get("preset").and_then(Value::as_str) {
                Some(name) => device(name).ok_or_else(|| {
                    format!("no device {name}; use one of {}", DEVICES.iter().map(|d| d.0).collect::<Vec<_>>().join(", "))
                })?,
                None => ("custom", int("width", 0), int("height", 0), params.get("userAgent").and_then(Value::as_str)),
            };
            browser.set_user_agent(tab, ua)?;
            let v = browser.set_viewport(width, height);
            Ok(json!({ "device": id, "width": v.width, "height": v.height, "userAgent": ua.unwrap_or("default") }))
        }
        "review" => {
            if s("url").is_empty() { return Err("review needs a URL".into()); }
            let (id, agent) = (params.get("id").and_then(Value::as_str), params.get("agent").and_then(Value::as_str));
            browser.review(&s("url"), &s("note"), id, agent).map(|_| json!({}))
        }
        "dom" => run(&scripts::dom_tree(), json!({ "selector": s("selector"), "depth": int("depth", 3) })),
        "element" => {
            if s("selector").is_empty() { return Err("element needs a selector".into()); }
            let props = params.get("properties").cloned().unwrap_or(json!([]));
            run(&scripts::element(), json!({ "selector": s("selector"), "properties": props }))
        }
        "highlight" => run(scripts::HIGHLIGHT, json!({ "selector": s("selector") })),
        "storage" => {
            let mut out = run(scripts::WEB_STORAGE, json!({}))?;
            // The cookies scripts can see (not HttpOnly ones).
            let cookies = browser.evaluate(tab, "document.cookie")?;
            let list: Vec<Value> = cookies.as_str().unwrap_or_default().split("; ").filter(|c| !c.is_empty()).map(|c| {
                let (name, value) = c.split_once('=').unwrap_or((c, ""));
                json!({ "name": name, "value": value })
            }).collect();
            if let Some(o) = out.as_object_mut() { o.insert("cookies".into(), json!(list)); }
            Ok(out)
        }
        "set_cookie" => {
            if s("name").is_empty() { return Err("set_cookie needs a name".into()); }
            if boolean("httpOnly", false) { return Err("this browser can't set HttpOnly cookies".into()); }
            let mut cookie = format!("{}={}; path={}", s("name"), s("value"), if s("path").is_empty() { "/".into() } else { s("path") });
            if !s("domain").is_empty() { cookie += &format!("; domain={}", s("domain")); }
            if boolean("secure", false) { cookie += "; secure"; }
            if !s("sameSite").is_empty() { cookie += &format!("; samesite={}", s("sameSite")); }
            if let Some(e) = params.get("expires").and_then(Value::as_f64) { cookie += &format!("; max-age={}", (e - now()).max(0.0) as i64); }
            browser.evaluate(tab, &format!("document.cookie = {}", json!(cookie)))?;
            Ok(json!({}))
        }
        "delete_cookie" => {
            let script = format!(
                "(() => {{ const name = {}; const had = document.cookie.split('; ').some(c => c.split('=')[0] === name); \
                 for (const d of [{}, location.hostname, '.' + location.hostname]) document.cookie = name + '=; max-age=0; path=/' + (d ? '; domain=' + d : ''); \
                 return had ? 1 : 0; }})()",
                json!(s("name")), json!(s("domain")));
            Ok(json!({ "deleted": browser.evaluate(tab, &script)? }))
        }
        "edit_storage" => run(scripts::EDIT_STORAGE, json!({
            "area": params.get("area").and_then(Value::as_str).unwrap_or("local"),
            "action": s("action"), "key": s("key"), "value": s("value"),
        })),
        "clear_site_data" => {
            let script = "(async () => { let n = 0; try { n += localStorage.length; localStorage.clear(); } catch {} \
                try { n += sessionStorage.length; sessionStorage.clear(); } catch {} \
                for (const c of document.cookie.split('; ').filter(Boolean)) { document.cookie = c.split('=')[0] + '=; max-age=0; path=/'; n++; } \
                try { for (const d of await indexedDB.databases()) { indexedDB.deleteDatabase(d.name); n++; } } catch {} \
                return n; })()";
            Ok(json!({ "cleared": browser.evaluate(tab, script)? }))
        }
        "performance" => run(scripts::PERFORMANCE, json!({})),
        "dispatch_input" => {
            let events = params.get("events").cloned().unwrap_or(json!([])).to_string();
            Ok(json!({ "dispatched": run(scripts::DISPATCH_INPUT, json!({ "events": events }))? }))
        }
        "tabs" => Ok(json!({ "tabs": browser.tabs() })),
        "new_tab" => {
            let url = s("url");
            Ok(serde_json::to_value(browser.new_tab((!url.is_empty()).then_some(url.as_str()), boolean("activate", true))?)
                .unwrap_or_default())
        }
        "select_tab" => Ok(serde_json::to_value(browser.select_tab(&s("id"))?).unwrap_or_default()),
        "close_tab" => {
            browser.close_tab(&s("id"))?;
            Ok(json!({ "tabs": browser.tabs() }))
        }
        "close" => Err("only a headless browser can be closed; this one is someone's".into()),
        _ => Err(format!("this browser doesn't support {method}")),
    }
}

fn page_info(browser: &dyn Browser, tab: Option<&str>) -> Result<Value> {
    let p = browser.page_info(tab)?;
    Ok(json!({ "url": p.url, "title": p.title, "loading": p.loading,
               "viewport": { "width": p.viewport.width, "height": p.viewport.height } }))
}

fn now() -> f64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0)
}

const IPHONE_UA: &str = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1";
const IPAD_UA: &str = "Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1";

/// The device presets (PROTOCOL.md): id, width, height, user agent.
pub const DEVICES: &[(&str, i64, i64, Option<&str>)] = &[
    ("desktop", 1280, 800, None),
    ("laptop", 1440, 900, None),
    ("iphone", 393, 852, Some(IPHONE_UA)),
    ("iphone-pro-max", 440, 956, Some(IPHONE_UA)),
    ("ipad", 820, 1180, Some(IPAD_UA)),
    ("ipad-landscape", 1180, 820, Some(IPAD_UA)),
];

fn device(name: &str) -> Option<(&'static str, i64, i64, Option<&'static str>)> {
    let name = if name.is_empty() || name == "reset" { "desktop" } else { name };
    DEVICES.iter().copied().find(|d| d.0 == name)
}
