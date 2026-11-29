// User script (document start, main frame): collects Core Web Vitals into window.__agentVitals.
(() => {
  if (window.__agentVitals) return;
  const v = window.__agentVitals = { lcp: null, cls: 0, inp: null, fcp: null, longTasks: 0, longTaskTime: 0 };
  const obs = (type, fn, extra) => { try { new PerformanceObserver(l => l.getEntries().forEach(fn)).observe(Object.assign({ type, buffered: true }, extra || {})); } catch {} };
  obs('largest-contentful-paint', e => { v.lcp = { ms: e.startTime, element: e.element ? e.element.tagName.toLowerCase() + (e.element.id ? '#' + e.element.id : '') : null, url: e.url || undefined }; });
  let session = 0, sessionStart = 0, last = 0;
  obs('layout-shift', e => {
    if (e.hadRecentInput) return;
    if (e.startTime - last > 1000 || e.startTime - sessionStart > 5000) { session = 0; sessionStart = e.startTime; }
    session += e.value; last = e.startTime; v.cls = Math.max(v.cls, session);
  });
  obs('event', e => { if (e.interactionId && (!v.inp || e.duration > v.inp.ms)) v.inp = { ms: e.duration, type: e.name }; }, { durationThreshold: 16 });
  obs('paint', e => { if (e.name === 'first-contentful-paint') v.fcp = e.startTime; });
  obs('longtask', e => { v.longTasks++; v.longTaskTime += e.duration; });
})();
