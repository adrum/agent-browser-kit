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

A network request:

```json
{ "id": "n42", "url": "https://app.test/api/cart", "method": "POST", "type": "fetch",
  "status": 422, "started": 1764420000123, "duration": 84, "size": 312, "done": true,
  "requestHeaders": {}, "responseHeaders": {}, "requestBody": "…", "responseBody": "…",
  "page": "https://app.test/checkout" }
```

Hubs keep the latest few hundred per browser. They list them without headers
and bodies, and give the full request on request.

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
