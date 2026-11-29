// Function body. Navigation timing, resources, and the vitals vitals.js collected.
const nav = performance.getEntriesByType('navigation')[0];
const res = performance.getEntriesByType('resource');
const byType = {};
for (const r of res) { const t = byType[r.initiatorType] || (byType[r.initiatorType] = { count: 0, bytes: 0 }); t.count++; t.bytes += r.transferSize || 0; }
const v = window.__agentVitals || {};
const rate = (ms, good, poor) => ms == null ? undefined : ms <= good ? 'good' : ms <= poor ? 'needs improvement' : 'poor';
return {
  url: location.href,
  vitals: {
    lcp: v.lcp ? Object.assign({ rating: rate(v.lcp.ms, 2500, 4000) }, v.lcp) : null,
    cls: { value: Math.round((v.cls || 0) * 1000) / 1000, rating: (v.cls || 0) <= 0.1 ? 'good' : (v.cls || 0) <= 0.25 ? 'needs improvement' : 'poor' },
    inp: v.inp ? Object.assign({ rating: rate(v.inp.ms, 200, 500) }, v.inp) : null,
    fcp: v.fcp == null ? null : { ms: v.fcp, rating: rate(v.fcp, 1800, 3000) },
    ttfb: nav ? { ms: nav.responseStart - nav.startTime, rating: rate(nav.responseStart - nav.startTime, 800, 1800) } : null,
  },
  timing: nav ? {
    dns: nav.domainLookupEnd - nav.domainLookupStart, connect: nav.connectEnd - nav.connectStart,
    request: nav.responseStart - nav.requestStart, response: nav.responseEnd - nav.responseStart,
    domInteractive: nav.domInteractive, domContentLoaded: nav.domContentLoadedEventEnd, load: nav.loadEventEnd,
    transferSize: nav.transferSize,
  } : null,
  resources: { count: res.length, bytes: res.reduce((a, r) => a + (r.transferSize || 0), 0), byType },
  longTasks: { count: v.longTasks || 0, ms: v.longTaskTime || 0 },
  memory: performance.memory ? { usedJSHeap: performance.memory.usedJSHeapSize } : undefined,
};
