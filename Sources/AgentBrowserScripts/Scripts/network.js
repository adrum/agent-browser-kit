// User script (document start): records fetch/XHR (headers, capped text bodies) and resource timing, posting each to agentNetwork.
(() => {
  if (window.__agentNetwork) return;
  window.__agentNetwork = true;
  const MAX_BODY = 256 * 1024;
  const post = r => { try { window.webkit.messageHandlers.agentNetwork.postMessage(r); } catch {} };
  let n = 0;
  const newID = p => p + (++n) + '-' + Math.random().toString(36).slice(2, 7);
  const textLike = ct => !ct || /json|text|javascript|xml|x-www-form-urlencoded|graphql/i.test(ct);
  const cap = s => (typeof s === 'string' && s.length > MAX_BODY) ? s.slice(0, MAX_BODY) + `\n…[cut at ${MAX_BODY} of ${s.length} characters]` : s;
  const bodyText = b => {
    if (b == null) return undefined;
    if (typeof b === 'string') return cap(b);
    if (b instanceof URLSearchParams) return cap(b.toString());
    if (b instanceof FormData) { const o = {}; for (const [k, v] of b) o[k] = typeof v === 'string' ? v : `[file ${v.name}]`; return cap(JSON.stringify(o)); }
    return `[${Object.prototype.toString.call(b).slice(8, -1)}]`;
  };
  const headersObj = h => { const o = {}; try { new Headers(h || {}).forEach((v, k) => { o[k] = v; }); } catch {} return o; };

  const origFetch = window.fetch;
  if (origFetch) window.fetch = function (input, init) {
    const req = input instanceof Request ? input : null;
    const url = String(req ? req.url : input);
    const method = ((init && init.method) || (req && req.method) || 'GET').toUpperCase();
    const base = { id: newID('f'), url: new URL(url, location.href).href, method, type: 'fetch',
      started: performance.now(), page: location.href,
      requestHeaders: headersObj((init && init.headers) || (req && req.headers)),
      requestBody: bodyText(init && init.body) };
    post(base);
    return origFetch.apply(this, arguments).then(async res => {
      const r = Object.assign({}, base, { status: res.status, done: true,
        duration: performance.now() - base.started, responseHeaders: headersObj(res.headers) });
      const ct = res.headers.get('content-type') || '';
      if (textLike(ct)) { try { r.responseBody = cap(await res.clone().text()); } catch {} }
      post(r);
      return res;
    }, err => {
      post(Object.assign({}, base, { done: true, duration: performance.now() - base.started, error: String(err && err.message || err) }));
      throw err;
    });
  };

  const XHR = XMLHttpRequest.prototype;
  const origOpen = XHR.open, origSend = XHR.send, origSetHeader = XHR.setRequestHeader;
  XHR.open = function (method, url) {
    this.__agent = { id: newID('x'), url: new URL(String(url), location.href).href,
      method: String(method || 'GET').toUpperCase(), type: 'xhr', requestHeaders: {}, page: location.href };
    return origOpen.apply(this, arguments);
  };
  XHR.setRequestHeader = function (k, v) {
    if (this.__agent) this.__agent.requestHeaders[String(k).toLowerCase()] = String(v);
    return origSetHeader.apply(this, arguments);
  };
  XHR.send = function (body) {
    const b = this.__agent;
    if (b) {
      b.started = performance.now();
      b.requestBody = bodyText(body);
      post(b);
      this.addEventListener('loadend', () => {
        const headers = {};
        (this.getAllResponseHeaders() || '').trim().split(/[\r\n]+/).forEach(line => {
          const i = line.indexOf(':'); if (i > 0) headers[line.slice(0, i).trim().toLowerCase()] = line.slice(i + 1).trim();
        });
        const r = Object.assign({}, b, { status: this.status, done: true, duration: performance.now() - b.started, responseHeaders: headers });
        if (this.status === 0) r.error = 'network error or blocked';
        if ((this.responseType === '' || this.responseType === 'text') && textLike(headers['content-type'])) {
          try { r.responseBody = cap(this.responseText); } catch {}
        }
        post(r);
      });
    }
    return origSend.apply(this, arguments);
  };

  // Everything fetch/XHR didn't cover, from resource timing.
  const fromEntry = e => {
    if (e.initiatorType === 'fetch' || e.initiatorType === 'xmlhttprequest') return;
    const at = t => t ? performance.timeOrigin + t : 0;
    post({ id: newID('r'), url: e.name, method: 'GET',
      type: e.entryType === 'navigation' ? 'document' : (e.initiatorType || 'other'),
      started: e.startTime, duration: e.duration, size: e.transferSize || 0,
      status: e.responseStatus || 0, done: true, page: location.href,
      // Absolute times (Unix milliseconds) and body sizes, for a DevTools
      // Network panel built from these loads.
      startedAt: at(e.startTime), responseStart: at(e.responseStart), responseEnd: at(e.responseEnd),
      encoded: e.encodedBodySize || 0, decoded: e.decodedBodySize || 0,
      contentType: e.contentType || '', protocol: e.nextHopProtocol || '' });
  };
  try {
    new PerformanceObserver(list => list.getEntries().forEach(fromEntry)).observe({ type: 'resource', buffered: true });
    new PerformanceObserver(list => list.getEntries().forEach(fromEntry)).observe({ type: 'navigation', buffered: true });
  } catch {}
})();
