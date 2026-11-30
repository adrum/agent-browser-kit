// Prepended to interactions.js. Arguments: showCursor (bool), cursorColor
// (CSS color). The agent's own cursor, so a person watching sees what it
// does: a labeled pointer that glides to each element an agent acts on,
// pulses on clicks, and fades when the agent stops. It takes no pointer
// events; DOM tools skip it (data-agent-overlay) and screenshots hide it
// (data-agent-cursor). Screencasts show it, so viewers see it too.
const cursor = !showCursor ? null : (window.__agentCursor || (window.__agentCursor = (() => {
  const el = document.createElement('div');
  el.setAttribute('data-agent-overlay', '');
  el.setAttribute('data-agent-cursor', '');
  el.style.cssText = 'position:fixed;left:0;top:0;z-index:2147483647;pointer-events:none;opacity:0;' +
    'transform:translate(-60px,-60px);transition:opacity .3s';
  el.innerHTML = '<svg width="22" height="24" viewBox="0 0 22 24" style="display:block;filter:drop-shadow(0 1px 2px rgba(0,0,0,.35))">' +
    '<path d="M3 2 L3 19 L7.6 14.6 L10.7 21.5 L13.6 20.3 L10.6 13.5 L17 13.5 Z" fill="' + cursorColor +
    '" stroke="white" stroke-width="1.6" stroke-linejoin="round"/></svg>' +
    '<span style="position:absolute;left:17px;top:18px;font:600 11px -apple-system,system-ui,sans-serif;color:#fff;' +
    'background:' + cursorColor + ';padding:2px 7px;border-radius:9px;white-space:nowrap;box-shadow:0 1px 3px rgba(0,0,0,.3)">Agent</span>';
  let x = -60, y = -60, fade;
  const root = () => document.body || document.documentElement;
  return {
    async move(nx, ny) {
      if (!el.isConnected) root().appendChild(el);
      clearTimeout(fade);
      const ms = Math.round(Math.min(650, 180 + Math.hypot(nx - x, ny - y) * 0.6));
      el.style.transition = `transform ${ms}ms cubic-bezier(.22,.8,.24,1), opacity .25s`;
      el.style.opacity = '1';
      el.style.transform = `translate(${nx}px, ${ny}px)`;
      x = nx; y = ny;
      await new Promise(r => setTimeout(r, ms + 40));
      fade = setTimeout(() => { el.style.opacity = '0'; }, 4000);
    },
    pulse() {
      const p = document.createElement('div');
      p.setAttribute('data-agent-overlay', '');
      p.setAttribute('data-agent-cursor', '');
      p.style.cssText = `position:fixed;left:${x - 15}px;top:${y - 15}px;width:30px;height:30px;border-radius:50%;` +
        `border:2px solid ${cursorColor};z-index:2147483646;pointer-events:none;opacity:.9;` +
        'transition:transform .45s ease-out,opacity .45s';
      root().appendChild(p);
      requestAnimationFrame(() => requestAnimationFrame(() => { p.style.transform = 'scale(1.9)'; p.style.opacity = '0'; }));
      setTimeout(() => p.remove(), 520);
    },
  };
})()));
const glide = async el => {
  if (!cursor) return;
  const r = el.getBoundingClientRect();
  await cursor.move(r.left + Math.min(r.width / 2, 40), r.top + Math.min(r.height / 2, 20));
};
