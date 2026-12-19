//! The page scripts, the same files the Swift package uses
//! (`Sources/AgentBrowserScripts/Scripts`).
//!
//! User scripts run at document start in every frame (vitals: main frame
//! only). The rest are function bodies: they may `await` and `return`, and
//! read named arguments; [`call`] wraps one with its arguments as a script
//! an engine can run and await.
//!
//! The scripts report through `window.webkit.messageHandlers.<name>`
//! (`agentConsole`, `agentNetwork`, `agentPick`). Engines without it inject
//! [`message_shim`] first, at document start.

use serde_json::Value;

macro_rules! script {
    ($name:literal) => {
        include_str!(concat!("../../Sources/AgentBrowserScripts/Scripts/", $name, ".js"))
    };
}

/// Message handler names the scripts post to.
pub const CONSOLE_HANDLER: &str = "agentConsole";
pub const NETWORK_HANDLER: &str = "agentNetwork";
pub const PICK_HANDLER: &str = "agentPick";

// User scripts (document start).
pub const CONSOLE: &str = script!("console");
pub const NETWORK: &str = script!("network");
/// Main frame only.
pub const VITALS: &str = script!("vitals");

// Function bodies.
pub fn interactions() -> String { [script!("agent-cursor"), script!("interactions")].join("\n") }
pub fn dom_tree() -> String { [script!("selector"), script!("dom-tree")].join("\n") }
pub fn element() -> String { [script!("selector"), script!("element")].join("\n") }
pub fn pick() -> String { [script!("selector"), script!("pick")].join("\n") }
pub const ELEMENTS: &str = script!("elements");
pub const WAIT_FOR: &str = script!("wait-for");
pub const HIGHLIGHT: &str = script!("highlight");
pub const WEB_STORAGE: &str = script!("web-storage");
pub const EDIT_STORAGE: &str = script!("edit-storage");
pub const PERFORMANCE: &str = script!("performance");
pub const DISPATCH_INPUT: &str = script!("dispatch-input");

/// A function body and its named arguments as one expression that
/// evaluates to a promise of the body's result.
pub fn call(body: &str, args: &Value) -> String {
    let empty = serde_json::Map::new();
    let names: Vec<&String> = args.as_object().unwrap_or(&empty).keys().collect();
    let params = names.iter().map(|n| n.as_str()).collect::<Vec<_>>().join(", ");
    format!("(async ({{ {params} }}) => {{\n{body}\n}})({args})")
}

/// `window.webkit.messageHandlers` for an engine that has another way to
/// post to the app: `post` is a JavaScript function expression taking one
/// string, such as `m => window.chrome.webview.postMessage(m)`. Each
/// message arrives as JSON: `{ "handler": "agentConsole", "body": … }`.
pub fn message_shim(post: &str) -> String {
    format!(
        r#"(() => {{
  if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.agentConsole) return;
  const post = {post};
  const handler = name => ({{ postMessage: body => post(JSON.stringify({{ handler: name, body }})) }});
  window.webkit = window.webkit || {{}};
  window.webkit.messageHandlers = Object.assign(window.webkit.messageHandlers || {{}}, {{
    agentConsole: handler('agentConsole'), agentNetwork: handler('agentNetwork'), agentPick: handler('agentPick'),
  }});
}})();"#
    )
}

/// Every user script an engine injects at document start, in order: the
/// shim (when `post` is given), console, network, then vitals (main frame
/// only, so returned apart).
pub fn user_scripts(post: Option<&str>) -> (String, &'static str) {
    let mut all = String::new();
    if let Some(post) = post {
        all.push_str(&message_shim(post));
        all.push('\n');
    }
    all.push_str(CONSOLE);
    all.push('\n');
    all.push_str(NETWORK);
    (all, VITALS)
}
