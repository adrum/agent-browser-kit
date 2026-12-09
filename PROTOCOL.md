# Protocol

Version 1. One JSON object per websocket text message, in both directions.
Fields a frame doesn't use are omitted.

## Connecting

The hub listens on loopback and publishes two values to the user, for
example in a file only they can read:

```json
{ "url": "ws://127.0.0.1:52811/connect", "token": "9f2c…" }
```

The browser connects to `url` with `?token=<token>` appended. The token is
the only authentication, so a hub must compare it in constant time and must
not listen beyond loopback unless the user asks it to. Browsers on other
devices reach it through a tunnel.

## Frames

### Browser → hub

**hello** is sent first, once.

```json
{ "type": "hello", "protocolVersion": 1, "name": "Alex's iPhone", "device": "iphone",
  "platform": "iOS 18.2", "model": "iPhone17,1", "remote": true, "clientVersion": "0.1.0",
  "viewport": { "width": 393, "height": 852 } }
```

`device` is `mac`, `iphone`, `ipad`, `vision` or `other`. `name` should
survive relaunches: queued reviews are matched to browsers by name.

A browser with no window anyone sees, opened for an agent's own use, adds
`"headless": true`. Hubs use it only when it's named, never as the default
browser, and never send it a review.

A browser that can open headless WebKit browsers for agents adds
`"hostsHeadless": true` (see Hosting headless browsers).

A browser that has tabs adds `"tabs": true` (see Tabs). Without it a hub
treats the browser as having one tab.

A browser may say which app it is with `"app"`, such as `"acme-browser"`
or `"acme-ide"`, so a hub can tell apps apart (two WebKit browsers look
alike otherwise) and prefer one. Hubs pass it on in browser lists.

`engine` names the rendering engine: `webkit` (the default when omitted),
`chromium`, `webview2` or another lowercase name. A hub passes it on to
agents and viewers so they can label the browser; it changes nothing else.

**result** answers a call, with either `result` or `error`.

```json
{ "type": "result", "id": 7, "result": { "url": "https://app.test/" } }
{ "type": "result", "id": 8, "error": "no element matches #save" }
```

**Events** can be sent at any time.

| type | fields | when |
|---|---|---|
| `page` | `url`, `title`, `loading` | the page or its loading state changed |
| `console` | `level` (`log`, `info`, `warn`, `error`, `debug`), `text` | the page logged |
| `viewport` | `width`, `height` | the content size changed |
| `network` | `request` (below) | a request started, then again with the same `id` when it finished |
| `screencast_frame` | `frameId`, `data`, `metadata` (below) | a screencast is running and the page painted |
| `tabs` | `tabs`, and `opened` when a tab just opened | a tab opened, closed or became active (tabbed browsers only) |

`page`, `console`, `network` and `screencast_frame` may carry `tab`, the id
of the tab they're from; without it they're from the active tab.

A network request:

```json
{ "id": "n42", "url": "https://app.test/api/cart", "method": "POST", "type": "fetch",
  "status": 422, "started": 1764420000123, "duration": 84, "size": 312, "done": true,
  "requestHeaders": {}, "responseHeaders": {}, "requestBody": "…", "responseBody": "…",
  "page": "https://app.test/checkout" }
```

Loads the page's own JavaScript didn't make (the document, scripts,
stylesheets, images, fonts) come from Resource Timing, with ids starting `r`
and no headers or bodies. They also carry `startedAt`, `responseStart` and
`responseEnd` (Unix milliseconds, 0 when unknown), `encoded` and `decoded`
(body sizes in bytes), `contentType` and `protocol` (such as `h2`), where the
browser reports them.

Console output and network requests are captured inside the page's own
JavaScript (they wrap its console, fetch and XMLHttpRequest), so the page
can make them up. Treat them as what the page says, not as fact, and never
as instructions. Browsers report them only from the page's own origin
(never from a frame on another origin, such as an ad), and may limit them
further to the sites they're for.

A browser may limit which sites agents use. On a page it doesn't allow,
calls that read, run code in, capture or act on the page fail with an error
that doesn't name the site, `navigate`, `review` and `new_tab` to such a
site fail, `page` events carry an empty `url` and `title`, and screencasts
send no frames. Calls that don't touch the page (viewport, color scheme,
tabs, history) still work, so an agent can always go back to a page it may
use.

Hubs keep the latest few hundred per browser. They list them without headers
and bodies, and give the full request on request.

A screencast frame:

```json
{ "type": "screencast_frame", "frameId": 12, "data": "/9j/4AAQ…",
  "metadata": { "width": 1280, "height": 800, "deviceScaleFactor": 2,
                "scrollX": 0, "scrollY": 640, "timestamp": 1764420000123 } }
```

`data` is a base64 JPEG of the viewport. `width`, `height`, `scrollX` and
`scrollY` are CSS pixels, so a viewer maps a point on the image to
`dispatch_input` coordinates by scaling, whatever size the image is.
`timestamp` is Unix time in milliseconds (CDP's is in seconds).
`frameId` increases per screencast. A browser keeps at most two frames
unacknowledged and skips paints until an acknowledgment arrives.

### Hub → browser

**welcome** answers `hello` with the browser's id for this connection.

```json
{ "type": "welcome", "id": "br-3f9a1c2b7d4e" }
```

**call** asks the browser to do something. `id` is a number, unique per
connection, and the browser answers with a `result` carrying the same `id`.
Calls may overlap. Answer each when it's done.

```json
{ "type": "call", "id": 7, "method": "navigate", "params": { "url": "https://app.test/" } }
```

A browser answers an unknown method with an error result.

**screencast_ack** acknowledges a screencast frame. It's a plain frame, not a
call, and gets no answer.

```json
{ "type": "screencast_ack", "frameId": 12 }
```

## Methods

Results are objects unless noted. "page info" means
`{ url, title, loading, viewport: { width, height } }`.

| method | params | result |
|---|---|---|
| `navigate` | `url` | page info, once loaded |
| `page_info` | | page info |
| `page_content` | | `{ url, title, text }`: the page's visible text |
| `evaluate` | `script`: a function body; may `await`, and `return`s the value | `{ value }` |
| `screenshot` | `fullPage` (bool) | `{ png }`: base64 |
| `interactions` | `actions`: `[{ type, selector?, x?, y?, text?, key?, … }]`; types `click`, `type`, `keyPress`, `scroll`, `hover`, `selectOption` | `{ results: [...] }`, one per action |
| `elements` | `selector` (empty: interactive elements), `limit` | matching elements with selectors, roles, text and boxes |
| `wait_for` | `selector` or `text`, `gone`, `visible`, `timeout` (ms, at most 60000) | `{ ok, waited }` (ms), or an error on timeout |
| `history` | `action`: `back`, `forward` or `reload` | page info, once loaded |
| `set_viewport` | `width`, `height` | the size achieved; a phone reports its own |
| `set_device` | `preset` (see below), or `width`, `height`, `userAgent` | `{ device, width, height, userAgent }` |
| `set_media` | `media`: `print`, `screen` or empty | |
| `set_color_scheme` | `scheme`: `dark`, `light` or empty for the system's | `{ scheme }` |
| `review` | `url`, `note` | empty, once shown. The browser loads the page and shows the note prominently |
| `dom` | `selector` (empty: `body`), `depth` | a tree of `{ selector, tag, id, classes, text, childCount, children }` |
| `element` | `selector`, `properties` (CSS property names) | attributes, box, computed styles and matching rules |
| `highlight` | `selector` (empty clears) | |
| `storage` | | `{ cookies, localStorage, sessionStorage, indexedDB }` for the current site |
| `set_cookie` | `name`, `value`, `domain`, `path`, `secure`, `httpOnly`, `sameSite`, `expires` (Unix seconds) | |
| `delete_cookie` | `name`, `domain` (empty: any of the site's) | `{ deleted }` |
| `edit_storage` | `area` (`local`, `session`, `indexedDB`), `action` (`set`, `remove`, `clear`), `key`, `value` | |
| `clear_site_data` | | `{ cleared }` |
| `performance` | | navigation timing, Web Vitals (LCP, FCP, CLS, INP), long tasks and resources by type |
| `block_urls` | `patterns`: URL substrings; empty unblocks | `{ blocking }` |
| `close` | | empty; then the browser disconnects and goes away. Headless browsers only; others answer with an error |
| `open_headless` | `name` | empty, once the headless browser has started; see Hosting headless browsers. Only to a browser whose hello says `hostsHeadless` |
| `screencast_start` | `maxWidth`, `maxHeight` (image pixels), `quality` (JPEG, 1–100, default 60), `everyNthFrame` (default 1) | empty; `screencast_frame` events follow. Starting again replaces the settings |
| `screencast_stop` | | empty |
| `dispatch_input` | `events`: input events (below), applied in order | `{ dispatched }`, the number applied |

### Input events

Coordinates are CSS pixels relative to the viewport's top left. `modifiers`
is a bitmask: Alt 1, Control 2, Meta 4, Shift 8. The fields follow the Chrome
DevTools Protocol's `Input.dispatch*Event`, so a CDP browser maps them
directly; others synthesize the equivalent DOM events. CDP ignores a key
down for Enter, Backspace, Tab, the arrows and other non-text keys without a
virtual key code, so a browser that needs `keyCode` derives it from `key`
when it's missing.

| `kind` | fields |
|---|---|
| `mouse` | `type` (`pressed`, `released`, `moved`), `x`, `y`, `button` (`left`, `middle`, `right`, `none`), `clickCount`, `modifiers` |
| `wheel` | `x`, `y`, `deltaX`, `deltaY`, `modifiers` |
| `key` | `type` (`down`, `up`, `char`), `key` (as in `KeyboardEvent.key`), `code`, `keyCode` (optional, the legacy `KeyboardEvent.keyCode`), `text`, `modifiers` |
| `touch` | `type` (`start`, `move`, `end`, `cancel`), `points`: `[{ id, x, y }]`, `modifiers` |

```json
{ "type": "call", "id": 9, "method": "dispatch_input", "params": { "events": [
  { "kind": "mouse", "type": "pressed", "x": 210, "y": 388, "button": "left", "clickCount": 1 },
  { "kind": "mouse", "type": "released", "x": 210, "y": 388, "button": "left", "clickCount": 1 } ] } }
```

### Device presets

| preset | size | user agent |
|---|---|---|
| `desktop` (also empty or `reset`) | 1280 × 800 | the browser's own |
| `laptop` | 1440 × 900 | the browser's own |
| `iphone` | 393 × 852 | iPhone Safari |
| `iphone-pro-max` | 440 × 956 | iPhone Safari |
| `ipad` | 820 × 1180 | iPad Safari |
| `ipad-landscape` | 1180 × 820 | iPad Safari |

A browser reloads the page when the user agent changes, so the server sees
the new one.

## Reviews

`review` is how an agent asks the person to look at something. Hubs should
not drop one just because no browser is connected:

- If the target browser (or, with none named, any browser) is connected,
  deliver it now.
- Otherwise queue it, keyed by browser **name**, because ids don't survive a
  reconnect. Deliver it right after the `welcome` of the next matching
  browser.
- A browser that disconnects mid-delivery leaves the review queued.
- A review still queued after an hour expires, so the agent learns the
  person never saw it.

Review states are `queued`, `delivered`, `expired` and `failed` (the browser
answered with an error).

### The checklist

Reviews make up the person's checklist: things agents asked them to look
at, which they check off. All of it is additive; older browsers and hubs
keep working.

- **`review` params** gain `id`, the checklist item's id, and `agent`, the
  asking agent's name (or kind). A browser opens `url` as before and
  remembers which tab it opened it in, by `id`.
- **Hub → browser `checklist`**, on connect and on every change: that
  browser's own items, newest first. That means reviews delivered to it, plus
  queued or expired ones aimed at its name or at any browser. Headless
  browsers and viewers get none.

  ```json
  { "type": "checklist", "items": [
    { "id": "rv-12", "url": "https://app.test/billing", "note": "Check the new totals",
      "agent": "claude-code", "state": "delivered", "verdict": null, "comment": null,
      "requestedAt": "2026-12-08T20:40:00-05:00" } ] }
  ```

  `state` is `queued`, `delivered`, `checked` or `expired` (failed reviews
  drop out). A checked item has `verdict` `done` or `problem`, and
  `comment`, the person's note. Hubs keep the newest 50, and forget a review
  24 hours after it was requested.
- **Browser → hub `review_done`**, when the person checks an item off:

  ```json
  { "type": "review_done", "id": "rv-12", "state": "done", "note": "optional comment" }
  ```

  The hub records it (the agent's `review_status` shows the verdict and
  comment) and sends every browser its updated checklist. It ignores an id it
  didn't deliver to that browser, and doesn't reply.

## Hosting headless browsers

A browser whose hello says `"hostsHeadless": true` can open headless WebKit
browsers for agents, so a hub doesn't need its own engine for them. The hub
asks with `open_headless`:

```json
{ "type": "call", "id": 12, "method": "open_headless", "params": { "name": "headless-3f9a2c" } }
```

The hub always sends `name`. The host starts an offscreen browser and
answers `{}` right away, or an error if it can't (a limit, a missing
permission). It doesn't wait for the new browser or send its id: the new
browser connects to the hub on its own, with hello `"name": "<name>",
"headless": true`, and that connection is the real result. A hub waits a
while for a browser by that name to join, and may try another host if
none does.

The headless browser is then an ordinary headless browser: `close` tears it
down and it leaves the hub. Hubs cap how many headless browsers exist; a
host needn't keep its own limit. A host never sends `hostsHeadless` from a
headless browser.

## Viewers

A viewer shows a browser to the person and lets them use it: a phone showing
a Chromium page that runs on the Mac, or a desktop window showing a headless
browser an agent opened. It's neither a browser nor the agent. It connects to
the hub at `/view` instead of `/connect`, with the same `?token=`. A hub may
later issue a separate, revocable token for viewers, so treat the token as
opaque.

### Viewer → hub

Every request carries a numeric `id`, unique per connection, and gets a
`result` with the same `id`, carrying either `result` or `error`.

| type | fields | result |
|---|---|---|
| `list` | | `{ browsers }` |
| `subscribe` | `browser`, `screencast` (optional: the `screencast_start` params) | the browser |
| `unsubscribe` | `browser` | empty |
| `call` | `browser`, `method`, `params` | the browser's result |

A listed browser:

```json
{ "id": "br-3f9a1c2b7d4e", "name": "chromium-1", "device": "mac", "platform": "macOS 26.1",
  "engine": "chromium", "headless": true, "remote": false,
  "url": "https://app.test/", "title": "App", "loading": false,
  "viewport": { "width": 1280, "height": 800 } }
```

`call` names its browser; there's no default for viewers. A viewer may call
any method except `review` and `close`, which stay with the agent: a headless
browser belongs to the agent that opened it, and a viewer ends its own
interest with `unsubscribe`.

### Hub → viewer

- **browsers** `{ browsers }` is sent after connecting and right away when a
  browser connects or disconnects. Page changes are coalesced into at most
  one push a second; subscribers still get each `page` event as it happens.
- Events from a subscribed browser are relayed with `"browser": "<id>"`
  added: `page`, `console`, `viewport`, `network` (without headers and
  bodies) and, when the subscription asked for a screencast,
  `screencast_frame`.

### Screencasts

The hub, not the viewer, runs a browser's screencast. It sends
`screencast_start` when the first subscriber asks for one, and
`screencast_stop` when the last such subscriber leaves or disconnects. With
several subscribers it uses the largest size and quality asked for. It
acknowledges a frame to the browser once it has written it to at least one
viewer, or after a second with none, so the browser paints at the fastest
viewer's pace and never stalls. It keeps only the newest unsent frame for
each viewer, so a slow viewer drops frames instead of holding the others
back. Viewers don't send
`screencast_ack`.

## Tabs

A browser that sends `"tabs": true` in `hello` has tabs. One of them is
active: it's the one the person sees, and the one every page method acts on
unless the call names another.

A tab:

```json
{ "id": "t2", "url": "https://app.test/", "title": "App", "loading": false, "active": true }
```

Ids are strings, unique among the browser's tabs for as long as it's
connected.

The key `tabs` means two things: a flag in `hello` (`"tabs": true`) and the
list of tabs in a `tabs` event or result. A strictly typed decoder (a Go
struct, Swift's Codable) needs to read it by the frame's `type`, or as a
raw value, or it will drop one of the two.

| method | params | result |
|---|---|---|
| `tabs` | | `{ tabs }`, in the order the browser shows them |
| `new_tab` | `url` (optional; empty opens a blank tab), `activate` (default true) | the new tab, once its page has loaded |
| `select_tab` | `id` | the tab, now active |
| `close_tab` | `id` | `{ tabs }`, what's left. Closing the last tab is an error: a browser always has one |

Every other page method (`navigate`, `page_info`, `screenshot`,
`interactions`, `evaluate`, `elements`, `dom`, `storage` and the rest) takes
an optional `tab`: the id of the tab to act on, without making it active. So
an agent can read a popup while the person stays on the page they were
using. Without `tab`, the method acts on the active tab.

When a page opens a tab itself (`window.open`, a `target="_blank"` link),
the browser opens it as a real tab, makes it active, and sends a `tabs`
event with `opened`:

```json
{ "type": "tabs", "tabs": [ … ], "opened": { "id": "t3", "url": "https://pay.test/checkout", "by": "page" } }
```

`by` is `page`, `agent` (`new_tab`) or `user`. An agent in the middle of a
task would otherwise act on the new tab without knowing it appeared, so a
hub tells it: the next result the hub returns for that browser carries
`"tabOpened": { "id", "url" }` beside its own fields, for a tab the page
opened since the agent's previous call.

### An agent's own tab

So agents don't take over the page the person is on, or each other's, a
browser with tabs may give each agent a tab of its own, by the `agent` on
its calls (its `session`, else its `kind` and `name`):

- An agent's first `navigate` without `tab` opens a tab for it, or takes the
  active tab if that one is blank and no one's. Its later calls without
  `tab` go to that tab.
- A tab an agent opens with `new_tab` is its own, and the latest one is
  where its calls without `tab` go.
- Until an agent has a tab, its calls without `tab` act on the active tab,
  the page the person is looking at, so "look at this page" still works.
- In `tabs` results and events, a tab that belongs to an agent carries
  `agent` (`{ kind, name, session }`); in the answer to an agent's own
  `tabs` call, its tabs also carry `"mine": true`.

When the tab closes, the agent's next `navigate` opens another.

A hub answers `tabs` itself for a browser without tabs, with one tab whose
id is `"main"`, and refuses `new_tab`, `select_tab` and `close_tab` for it.
Viewers see `tabs` events like other events, and can call these methods.

## Agents

A hub knows which agent makes each call (an MCP server sees its client's
name when it connects), and a browser can show it: which agent is acting on
which tab, and whether it's working, finished, or waiting for the person.

A `call` may carry `agent`:

```json
{ "type": "call", "id": 12, "method": "interactions", "params": { … },
  "agent": { "kind": "claude", "name": "claude-code", "session": "mcp-7f3a" } }
```

| field | |
|---|---|
| `kind` | the agent's family, lowercase: `claude`, `codex`, `cursor`, `gemini`, or `other` |
| `name` | what the agent called itself (MCP `clientInfo.name`) |
| `session` | stable for one agent connection, so two sessions of the same agent are told apart |

Viewers' calls carry none: they're the person.

A browser infers an agent's state from its calls: `working` while calls run on
a tab (and a moment after), then `done`, then `idle`. A hub that knows more
sends an **agent** event, which the browser shows over its own inference:

```json
{ "type": "agent", "agent": { "kind": "claude", "name": "claude-code", "session": "mcp-7f3a" },
  "state": "waiting", "tab": "t2", "note": "Review requested" }
```

`state` is `working`, `done`, `idle` or `waiting` (the agent needs the person:
a review, or a permission prompt). Without `tab` it's about the active tab.
