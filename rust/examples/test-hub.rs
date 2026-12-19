//! A hub for trying a browser by hand: it accepts one browser, prints what
//! it sends, and sends it the calls you type, one per line as
//! `method {json params}`.
//!
//!     cargo run --example test-hub -- 127.0.0.1:7777 secret
//!     navigate {"url": "https://app.test/"}
//!     page_content {}

use serde_json::{json, Value};
use std::io::BufRead;
use std::net::TcpListener;
use std::time::Duration;
use tungstenite::Message;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let address = args.get(1).cloned().unwrap_or_else(|| "127.0.0.1:7777".into());
    let token = args.get(2).cloned().unwrap_or_else(|| "secret".into());
    let listener = TcpListener::bind(&address).expect("bind");
    eprintln!("waiting for a browser at ws://{address}/connect with token {token}");
    let (stream, _) = listener.accept().expect("accept");
    let mut ws = tungstenite::accept_hdr(stream, |req: &tungstenite::handshake::server::Request, res| {
        let ok = req.uri().query().unwrap_or_default().split('&').any(|p| p == format!("token={token}"));
        if ok { Ok(res) } else { Err(tungstenite::http::Response::builder().status(401).body(None).unwrap()) }
    })
    .expect("handshake");
    ws.send(Message::text(json!({ "type": "welcome", "id": "br-test" }).to_string())).expect("welcome");
    ws.get_ref().set_read_timeout(Some(Duration::from_millis(100))).ok();

    let (tx, rx) = std::sync::mpsc::channel::<String>();
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines().map_while(Result::ok) {
            let _ = tx.send(line);
        }
    });
    let mut id = 0;
    loop {
        while let Ok(line) = rx.try_recv() {
            let (method, params) = line.trim().split_once(' ').unwrap_or((line.trim(), "{}"));
            if method.is_empty() { continue; }
            id += 1;
            let params: Value = serde_json::from_str(params).unwrap_or(json!({}));
            let call = json!({ "type": "call", "id": id, "method": method, "params": params });
            ws.send(Message::text(call.to_string())).expect("send");
        }
        match ws.read() {
            Ok(Message::Text(text)) => {
                let mut v: Value = serde_json::from_str(&text).unwrap_or(Value::Null);
                // Screenshots are long: say how long instead.
                if let Some(png) = v.pointer_mut("/result/png") {
                    *png = json!(format!("<{} base64 bytes>", png.as_str().map_or(0, str::len)));
                }
                println!("{v}");
            }
            Ok(Message::Close(_)) => break,
            Ok(_) => {}
            Err(tungstenite::Error::Io(e)) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {}
            Err(e) => {
                eprintln!("{e}");
                break;
            }
        }
    }
}
