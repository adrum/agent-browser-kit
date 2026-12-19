use agent_browser_kit::*;
use serde_json::{json, Value};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;
use tungstenite::Message;

/// A browser with one page, recording what it's asked.
#[derive(Default)]
struct FakeBrowser {
    url: Mutex<String>,
    scripts: Mutex<Vec<String>>,
    connected: Mutex<Option<String>>,
}

impl Browser for FakeBrowser {
    fn tabs(&self) -> Vec<Tab> {
        vec![Tab { id: "t1".into(), url: self.url.lock().unwrap().clone(), title: "Page".into(), loading: false, active: true }]
    }
    fn page_info(&self, _tab: Option<&str>) -> Result<PageInfo> {
        Ok(PageInfo { url: self.url.lock().unwrap().clone(), title: "Page".into(), loading: false, viewport: Viewport { width: 800, height: 600 } })
    }
    fn navigate(&self, _tab: Option<&str>, url: &str) -> Result<()> {
        *self.url.lock().unwrap() = url.into();
        Ok(())
    }
    fn history(&self, _tab: Option<&str>, _action: &str) -> Result<()> { Ok(()) }
    fn evaluate(&self, _tab: Option<&str>, script: &str) -> Result<Value> {
        self.scripts.lock().unwrap().push(script.into());
        if script == "document.body ? document.body.innerText : ''" { return Ok(json!("hello")); }
        Ok(json!(42))
    }
    fn screenshot(&self, _tab: Option<&str>, _full: bool) -> Result<Vec<u8>> { Ok(vec![1, 2, 3]) }
    fn agents_may_use(&self, url: &str) -> bool { url.contains(".test") }
    fn connection_changed(&self, id: Option<&str>) { *self.connected.lock().unwrap() = id.map(str::to_string); }
}

/// A hub that accepts one browser and lets the test drive it.
fn hub() -> (String, thread::JoinHandle<tungstenite::WebSocket<std::net::TcpStream>>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("ws://{}/connect", listener.local_addr().unwrap());
    let accept = thread::spawn(move || {
        let (stream, _) = listener.accept().unwrap();
        let mut ws = tungstenite::accept_hdr(stream, |req: &tungstenite::handshake::server::Request, res| {
            assert!(req.uri().query().unwrap_or_default().contains("token=secret"));
            Ok(res)
        }).unwrap();
        let hello: Value = match ws.read().unwrap() { Message::Text(t) => serde_json::from_str(&t).unwrap(), m => panic!("{m:?}") };
        assert_eq!(hello["type"], "hello");
        assert_eq!(hello["protocolVersion"], 1);
        assert_eq!(hello["name"], "Test PC");
        assert_eq!(hello["tabs"], true);
        assert_eq!(hello["engine"], "webview2");
        assert!(hello.get("headless").is_none());
        ws.send(Message::text(json!({ "type": "welcome", "id": "br-1" }).to_string())).unwrap();
        ws
    });
    (url, accept)
}

fn call(ws: &mut tungstenite::WebSocket<std::net::TcpStream>, id: i64, method: &str, params: Value) -> Value {
    ws.send(Message::text(json!({ "type": "call", "id": id, "method": method, "params": params }).to_string())).unwrap();
    loop {
        if let Message::Text(t) = ws.read().unwrap() {
            let frame: Value = serde_json::from_str(&t).unwrap();
            if frame["type"] == "result" && frame["id"] == id { return frame; }
        }
    }
}

#[test]
fn answers_calls_and_sends_events() {
    let (url, accept) = hub();
    let browser = Arc::new(FakeBrowser::default());
    let mut identity = Identity::new("Test PC", "other", "Windows 11");
    identity.engine = Some("webview2".into());
    let handle = Client::connect(&url, "secret", identity, browser.clone()).unwrap();
    let mut ws = accept.join().unwrap();
    assert_eq!(handle.browser_id(), "br-1");
    assert_eq!(browser.connected.lock().unwrap().as_deref(), Some("br-1"));

    let r = call(&mut ws, 1, "navigate", json!({ "url": "https://app.test/" }));
    assert_eq!(r["result"]["url"], "https://app.test/");
    assert_eq!(r["result"]["viewport"]["width"], 800);

    let r = call(&mut ws, 2, "page_content", json!({}));
    assert_eq!(r["result"]["text"], "hello");

    // Page scripts run as one awaited call with their arguments.
    let r = call(&mut ws, 3, "elements", json!({ "selector": "button" }));
    assert_eq!(r["result"], 42);
    let script = browser.scripts.lock().unwrap().last().unwrap().clone();
    assert!(script.starts_with("(async ({ "));
    assert!(script.contains("\"selector\":\"button\""));

    let r = call(&mut ws, 4, "screenshot", json!({}));
    assert_eq!(r["result"]["png"], "AQID");

    let r = call(&mut ws, 5, "teleport", json!({}));
    assert_eq!(r["error"], "this browser doesn't support teleport");

    // Agents can't open a site the browser keeps from them, or use one it's on.
    let r = call(&mut ws, 6, "navigate", json!({ "url": "https://bank.example/" }));
    assert!(r["error"].as_str().unwrap().contains("doesn't let agents open"));
    *browser.url.lock().unwrap() = "https://bank.example/".into();
    let r = call(&mut ws, 7, "page_content", json!({}));
    assert!(r["error"].as_str().unwrap().contains("doesn't let agents use"));
    // Pageless methods still work there.
    let r = call(&mut ws, 8, "tabs", json!({}));
    assert_eq!(r["result"]["tabs"][0]["id"], "t1");

    let r = call(&mut ws, 9, "set_device", json!({ "preset": "phone" }));
    assert!(r["error"].as_str().unwrap().starts_with("no device phone"));

    // Events, with the page hidden where agents may not look.
    handle.page_for(browser.as_ref(), "t1", "https://bank.example/", "Bank", false);
    handle.page_message("t1", "agentConsole", &json!({ "level": "warn", "text": "hi" }));
    let mut seen = vec![];
    ws.get_ref().set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    while seen.len() < 2 {
        if let Message::Text(t) = ws.read().unwrap() { seen.push(serde_json::from_str::<Value>(&t).unwrap()); }
    }
    assert_eq!(seen[0], json!({ "type": "page", "tab": "t1", "url": "", "title": "", "loading": false }));
    assert_eq!(seen[1], json!({ "type": "console", "tab": "t1", "level": "warn", "text": "hi" }));

    handle.close();
    for _ in 0..100 {
        if !handle.is_connected() { break; }
        thread::sleep(Duration::from_millis(20));
    }
    assert!(!handle.is_connected());
    assert_eq!(*browser.connected.lock().unwrap(), None);
}

/// The wrapped scripts are JavaScript an engine can run (checked with Node
/// when it's installed).
#[test]
fn wrapped_scripts_run() {
    let Ok(node) = which("node") else { return };
    let script = format!(
        "{};\n{}.then(v => console.log(JSON.stringify(v)))",
        "globalThis.window = globalThis",
        scripts::call("await null; return a + b.length;", &json!({ "a": 2, "b": "xyz" }))
    );
    let out = std::process::Command::new(node).arg("-e").arg(script).output().unwrap();
    assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), "5", "{}", String::from_utf8_lossy(&out.stderr));

    // The shim delivers messages as { handler, body }.
    let shim = format!(
        "globalThis.window = globalThis; const got = []; {}; window.webkit.messageHandlers.agentConsole.postMessage({{ level: 'log', text: 'x' }}); console.log(got[0]);",
        scripts::message_shim("m => got.push(m)")
    );
    let out = std::process::Command::new("node").arg("-e").arg(shim).output().unwrap();
    let msg: Value = serde_json::from_str(String::from_utf8_lossy(&out.stdout).trim()).unwrap();
    assert_eq!(msg, json!({ "handler": "agentConsole", "body": { "level": "log", "text": "x" } }));
}

fn which(name: &str) -> std::result::Result<String, ()> {
    let out = std::process::Command::new("which").arg(name).output().map_err(|_| ())?;
    let path = String::from_utf8_lossy(&out.stdout).trim().to_string();
    if path.is_empty() { Err(()) } else { Ok(path) }
}
