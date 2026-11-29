// User script (document start): forwards console output, errors and unhandled rejections to the agentConsole message handler.
(() => {
  const post = (level, args) => {
    try {
      const text = Array.from(args).map(a => {
        if (typeof a === 'string') return a;
        try { return JSON.stringify(a); } catch { return String(a); }
      }).join(' ');
      window.webkit.messageHandlers.agentConsole.postMessage({ level, text });
    } catch {}
  };
  for (const level of ['log', 'info', 'warn', 'error', 'debug']) {
    const original = console[level];
    console[level] = function (...args) { post(level, args); return original.apply(console, args); };
  }
  window.addEventListener('error', e => post('error', [e.message + (e.filename ? ` (${e.filename}:${e.lineno})` : '')]));
  window.addEventListener('unhandledrejection', e => post('error', ['Unhandled rejection: ' + (e.reason && e.reason.message || e.reason)]));
})();
